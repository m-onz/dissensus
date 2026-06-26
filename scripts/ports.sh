#!/usr/bin/env bash
#
# Discover the execution-layer RPC endpoints in a running Kurtosis enclave and
# emit the env line Dissensus reads at boot. Best-effort: Kurtosis output format
# varies by version, so if this comes up empty, fall back to:
#
#     kurtosis enclave inspect <enclave>
#
# and read the host:port mapped to each EL service's `rpc` port by hand.
#
# Usage:
#     ./scripts/ports.sh [enclave]            # prints: export DISSENSUS_CLIENTS=...
#     eval "$(./scripts/ports.sh dissensus)"  # apply it to the current shell
#
set -euo pipefail

ENCLAVE="${1:-dissensus}"

# EL service names look like:  el-1-geth-lighthouse , el-2-reth-teku
services=$(kurtosis enclave inspect "$ENCLAVE" 2>/dev/null \
  | grep -oE 'el-[0-9]+-[a-z]+-[a-z]+' | sort -u || true)

if [ -z "$services" ]; then
  echo "# no EL services found in enclave '$ENCLAVE' (is it running?)" >&2
  exit 1
fi

pairs=""
while read -r svc; do
  [ -z "$svc" ] && continue
  # `kurtosis port print` returns a full URL for the named port.
  url=$(kurtosis port print "$ENCLAVE" "$svc" rpc 2>/dev/null || true)
  [ -z "$url" ] && continue
  # el-1-geth-lighthouse -> geth
  name=$(printf '%s' "$svc" | sed -E 's/^el-[0-9]+-([a-z]+)-.*/\1/')
  pairs="${pairs}${pairs:+,}${name}=${url}"
done <<< "$services"

if [ -z "$pairs" ]; then
  echo "# found EL services but no rpc ports; run: kurtosis enclave inspect $ENCLAVE" >&2
  exit 1
fi

echo "export DISSENSUS_CLIENTS=\"$pairs\""
