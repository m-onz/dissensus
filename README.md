# Dissensus

A differential-testing harness for Ethereum **execution clients**, written in
Elixir. It fires one identical JSON-RPC request at every client in a local
devnet *at the same time*, normalizes the answers, and flags any disagreement.

That disagreement — *dissensus* — is the signal. If Geth accepts what Reth
rejects, or two clients return different results for the same call, you may be
looking at a **consensus-divergence** bug (a potential chain split) or a **DoS**
vector. These are the highest-severity bug classes in the Ethereum client
bounty programs, and they are invisible to a single client — you can only see
them by running several implementations side by side and diffing.

This repo is the **orchestration + differential-oracle layer**. The clients
themselves run as Docker containers in a local [Kurtosis](https://kurtosis.com)
devnet — the same harness the Ethereum Foundation uses to test network upgrades.

> ⚠️ **Ethical hard rule:** everything here runs against your *local* devnet.
> Firing a proof-of-concept at a public network (mainnet or public testnets) is
> illegal regardless of intent and disqualifies any bounty submission. The PoC
> must be demonstrated in the contained environment.

## Architecture

```
Dissensus.Application          ─ OTP supervision tree
├── Dissensus.Corpus           ─ DETS replay bank, one representative input per behavioral class
│   └── Dissensus.Fingerprint  ─ behavioral class id (dedup a bug by its shape, not its input)
├── Dissensus.Fleet            ─ DynamicSupervisor for the long-running fuzz fleet
│   └── Dissensus.Worker (×N)  ─ pick input → compare → minimize → record → enqueue mutants
├── Dissensus.ChainMonitor     ─ watches block hash/state-root agreement by height (chain-split detector)
├── Dissensus.Engine           ─ JWT-auth'd Engine API client + differential newPayload compare
│   ├── Dissensus.JWT          ─ HS256 bearer tokens for the authrpc port
│   └── Dissensus.Payload      ─ replay real blocks as ExecutionPayloads + corrupt them
├── Dissensus.Oracle           ─ concurrent RPC fan-out, divergence grouping + majority vote + DoS/latency
├── Dissensus.Normalizer       ─ canonicalize responses, classify errors  ← the hard part
├── Dissensus.Generator        ─ adversarial input gen (see strategies below)
├── Dissensus.Mutator          ─ perturb a finding to explore its neighbourhood (locality)
├── Dissensus.Minimizer        ─ shrink a divergence to its minimal trigger (delta-debugging)
├── Dissensus.Tx / Account     ─ tx signing: EIP-1559, blob (4844), malleable-signature (keccak/secp256k1/RLP)
├── Dissensus.RPC              ─ JSON-RPC 2.0 client, 3-way tagged outcomes
├── Dissensus.Findings         ─ persist each divergence as a self-contained reproducible bundle
├── Dissensus.Replay           ─ regression-replay the corpus + export native-fuzzer seeds
└── Dissensus.Client           ─ config-driven client registry
```

### Three detection loops

1. **Input fuzzing** (`Fleet`/`Worker`) — feed crafted inputs over RPC and diff
   the responses. The worker is a real feedback loop: a divergence is *minimized*
   to its smallest still-diverging form, then its *mutated neighbours* are queued
   for exploration (divergences cluster), and the corpus seeds future inputs.
2. **Chain monitoring** (`ChainMonitor`) — independently of any input, compare the
   `blockHash`/`stateRoot`/`receiptsRoot` every client reports for each height. A
   mismatch is a *live chain split* — the highest-severity finding, near-zero
   noise. `Dissensus.watch_chain()` starts it.
3. **Engine-API payload differential** (`Engine`/`Payload`) — the most direct
   consensus test. `engine_newPayload` is *how a block's validity is decided*, so
   feeding the same `ExecutionPayload` to every client's authenticated engine port
   and comparing the VALID/INVALID verdict tests exactly the question a chain
   split turns on — without going through block production or public RPC. Dissensus
   **replays** a real (valid-by-construction) block as the baseline, then
   **mutates** payload fields and checks every client rejects identically. A
   client that says VALID where the others say INVALID on the same payload is the
   literal chain-split mechanism. `Dissensus.replay_payload()` / `engine_fuzz()`.

### Liveness vs. DoS (the crash signal)

The `Oracle` distinguishes a node being **down** (connection refused → excluded,
not a divergence) from an input that made a node **time out / 500 / crash while
its peers answered** (`{:no_response, …}` → a participating outcome, so it
diverges). That second case is a denial-of-service finding — the exact signal a
naive harness throws away. Per-client latency is captured in `:latencies` too
("client A is 50× slower on this input" is a soft-DoS lead).

The intellectually load-bearing module is **`Normalizer`**. Naive byte-equality
on RPC responses drowns you in false positives (hex casing, differently-worded
error messages, deprecated fields). Over-normalize and you mask the real bug.
The normalizer:

- lower-cases hex (recursively, inside maps/lists);
- *classifies* errors into coarse families (`:execution_reverted`, `:gas_error`,
  …) so "both reverted" counts as agreement — while keeping *unrecognised* errors
  verbatim so a novel error path can't be silently merged;
- collapses `eth_call`/`eth_estimateGas` failures to one `:call_failed` class
  (the failure *reason* isn't consensus-observable);
- collapses `eth_sendRawTransaction` to **accept/reject** (gossip-propagated
  "already known" still counts as accepted, so it isn't a false divergence);
- drops deprecated/optional fields (e.g. `totalDifficulty`) via a per-method
  drop-list — the single place to tune away formatting-only noise.

### Generator strategies

Read-only (the `:mixed` pool — safe with no funded accounts):
`:precompile`, `:block_query`, `:storage`, `:access_list`, `:get_proof`,
`:get_logs`, `:trace_call` (callTracer).

Transaction (the `:tx` pool — needs the devnet's pre-funded keys, mutates
mempool):
- `:raw_tx` — validly-signed EIP-1559, boundary-pushed fields;
- `:malformed_tx` — payloads designed to fail *decoding*;
- `:malleable_tx` — valid-bytes-but-non-canonical signatures (EIP-2 high-s, bad
  yParity, zero r/s) — signature-validation divergence;
- `:blob_tx` — EIP-4844 type-3 network-wrapper txs with structural edge cases
  (blob/commitment/proof count mismatches, bad versioned-hash version bytes,
  wrong blob sizes) — the freshest, least-tested decoder/validation surface.

### Majority voting

With **3+** execution clients, a divergence has a majority that breaks the tie:
`Oracle` reports `majority` (the agreeing set) and `suspects` (the minority — the
likely-buggy clients). With only **2** clients a divergence is an unbreakable tie
(`majority: nil`, both suspect) — which is why the default devnet runs three.

## Setup

### Prerequisites

- **Docker** — here via [Colima](https://github.com/abiosoft/colima)
  (`brew install colima`). Start it with headroom for a 2-pair devnet:
  ```sh
  colima start --cpu 6 --memory 10 --disk 60
  ```
- **Kurtosis CLI** — `brew install kurtosis-tech/tap/kurtosis-cli`
- **Elixir** ~> 1.19 / OTP 28

### Boot the devnet

A heterogeneous **3-pair** network (`geth+lighthouse`, `reth+teku`,
`nethermind+nimbus`) — three execution clients so a divergence has a majority to
break the tie. Nethermind is paired with the lightweight Nimbus CL to stay inside
a 16 GB laptop's budget. The helper handles the Colima socket quirk for you:

```sh
./scripts/devnet.sh up      # prompts for sudo once (socket symlink), then boots
```

> **Colima note:** Kurtosis bind-mounts the Docker socket into helper containers
> by its `DOCKER_HOST` path, so that path must be valid on the host *and* inside
> the VM. Only `/var/run/docker.sock` is — so `devnet.sh` symlinks Colima's
> socket there (sudo, once per boot) and sets `DOCKER_HOST` accordingly.

Confirm it's alive (block number should climb):

```sh
export DOCKER_HOST="unix:///var/run/docker.sock"
kurtosis enclave inspect dissensus
```

### Point Dissensus at the clients

Kurtosis maps each client's RPC to a dynamic host port. Capture them into the
env var the app reads at boot:

```sh
eval "$(./scripts/ports.sh dissensus)"   # sets DISSENSUS_CLIENTS, DISSENSUS_ENGINE_CLIENTS, DISSENSUS_JWT_SECRET
```

`ports.sh` also discovers each client's **engine (authrpc) port** and downloads
the devnet's shared **JWT secret**, so the Engine-API differential
(`replay_payload`, `engine_fuzz`) is wired up by the same one-liner.

### Run the harness

```sh
iex -S mix
```
```elixir
Dissensus.clients()      # what we're pointed at (3 clients)
Dissensus.probe()        # one-shot: do clients agree on the head block?
Dissensus.compare("eth_call", [%{"to" => "0x0000000000000000000000000000000000000005", "data" => "0x..."}, "latest"])

Dissensus.watch_chain()                 # start the chain-split monitor
Dissensus.chain_status()                # checked / agreed / splits / last_height

Dissensus.replay_payload()              # replay a real block via engine_newPayloadV4 — VALID baseline
Dissensus.engine_fuzz(count: 50)        # corrupt payloads, check all clients reject identically

Dissensus.start(6)                      # 6-worker read-only fuzz fleet (:mixed)
Dissensus.start(3, strategy: :tx)       # transaction-validation fleet (incl. blob + malleable)
Dissensus.stats()                       # per-worker runs / finds / queued  (read before stop!)
Dissensus.stop()                        # halt the fleet
Dissensus.unwatch_chain()               # halt the monitor

Dissensus.findings()     # paths of recorded divergence JSON files
Dissensus.replay()       # re-run the corpus vs current clients (regression check)
Dissensus.export_seeds() # dump corpus as native-fuzzer seeds under data/seeds/
```

Each divergence is written to `data/findings/<stamp>-<method>-<id>/` as a
self-contained **bundle** — `README.md` (triage summary), `case.json` (the
replayable request), `divergence.json` (the per-group split with
majority/suspects and the behavioral fingerprint), `responses.json` (raw
per-client), `clients.json`, `metadata.json` (versions + chain id), and a
runnable `replay.exs`. That directory is what you attach to a bounty report.

The triggering input is banked in `data/corpus.dets`, keyed by a **behavioral
fingerprint** (`Dissensus.Fingerprint`) rather than `{method, params}`: a bug
discovered by a thousand mutated inputs occupies one corpus slot, and the worker
only writes a full bundle the first time it sees a class. `Dissensus.stats()`
reports `finds` (total divergences) vs. `classes` (distinct new classes) so you
can tell a new bug from another instance of a known one.

After upgrading a client, regression-check from the CLI:

```sh
DISSENSUS_CLIENTS="geth=...,reth=...,nethermind=..." mix dissensus.replay --export
```

## What's signal, what's noise

Differential testing produces a lot of *divergences that aren't bugs*. Knowing
which is which is the actual skill — and the live runs make the categories
concrete:

- **Formatting / deprecated fields** (e.g. Nethermind returns `totalDifficulty`,
  Geth/Reth omit it) — pure noise; suppress via the normalizer drop-list.
- **Error-reason / validation-ordering differences** — all clients *reject* an
  input but phrase it differently or check rules in a different order. Low signal;
  this is why `eth_call`/`sendRawTransaction` errors are collapsed.
- **Mempool-policy differences** — one client accepts a transaction another
  rejects as "underpriced" or "tip too low". These are **node-local policy, not
  consensus** — real behavioral differences, but not the bug class.
- **Input-leniency differences** — e.g. the block tag `"0x"` (not a valid
  QUANTITY): Geth/Reth reject it, Nethermind treats it as genesis. A genuine
  spec-compliance divergence, though low severity for read-only methods.
- **State / execution divergence** — clients disagree on the *result* of the same
  call or the *validity of the same block*. This is the high-severity target. It
  lives in execution and state-transition paths, not in mempool or error strings.
- **Crash / DoS** — one client times out, 500s, or crashes on an input its peers
  handle. Surfaced as `{:no_response, …}` divergence + latency outliers.
- **Chain split** — clients report different `blockHash`/`stateRoot` for the same
  height. Caught by `ChainMonitor`; the most critical class, almost noise-free.

The whole design — error collapsing, the field drop-list, accept/reject framing,
deterministic block tags, majority voting — exists to push the first four
categories down so the fifth stands out.

### Tear down

```sh
./scripts/devnet.sh down
```

## Tests

```sh
mix test
```

The oracle accepts an injectable `:rpc_fun`, so the divergence logic and the
normalizer are unit-tested with no devnet running.

## The white-box bridge

This is the **black-box** layer — diffing clients over the RPC boundary, the
cheapest way to surface a disagreement. To turn a flagged disagreement into a
confirmed, root-caused bug you drop into the target client's source (Go for Geth,
Rust for Reth, C# for Nethermind) and run its native **coverage-guided** fuzzer
(Go's native fuzzing, `cargo-fuzz`/libFuzzer).

`Dissensus.export_seeds/0` is the handoff: it writes the corpus as a starting
seed set a native fuzzer can ingest directly:

- `data/seeds/tx/*.bin` — raw transaction *bytes* for a transaction-decoder
  harness (Go `FuzzDecodeTx`, Rust `fuzz_target!`).
- `data/seeds/rpc/*.json` — `{method, params}` for replaying RPC-level inputs.

So the loop is: Dissensus discovers divergences black-box → banks them in the
corpus → exports them as seeds → a native in-process fuzzer explores around them
with coverage guidance → Dissensus replays any new divergence to confirm it
reproduces across clients. Read the client teams' GitHub Security Advisories to
learn the bug shapes before you go hunting.

## Dependencies

`req` (RPC transport) plus `ex_keccak`, `ex_secp256k1` (precompiled NIFs — no
Rust toolchain needed) and `ex_rlp` for transaction signing. `mix deps.get`
fetches everything.
