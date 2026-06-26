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
engine=""
while read -r svc; do
  [ -z "$svc" ] && continue
  # `kurtosis port print` returns a full URL for the named port.
  url=$(kurtosis port print "$ENCLAVE" "$svc" rpc 2>/dev/null || true)
  eurl=$(kurtosis port print "$ENCLAVE" "$svc" engine-rpc 2>/dev/null || true)
  # el-1-geth-lighthouse -> geth
  name=$(printf '%s' "$svc" | sed -E 's/^el-[0-9]+-([a-z]+)-.*/\1/')
  # kurtosis may return a bare host:port for `rpc` (no scheme) — ensure http://
  [ -n "$url" ] && pairs="${pairs}${pairs:+,}${name}=http://${url#http://}"
  # engine-rpc has no URL scheme from kurtosis (raw host:port) — prefix http://
  [ -n "$eurl" ] && engine="${engine}${engine:+,}${name}=http://${eurl#http://}"
done <<< "$services"

if [ -z "$pairs" ]; then
  echo "# found EL services but no rpc ports; run: kurtosis enclave inspect $ENCLAVE" >&2
  exit 1
fi

echo "export DISSENSUS_CLIENTS=\"$pairs\""
[ -n "$engine" ] && echo "export DISSENSUS_ENGINE_CLIENTS=\"$engine\""

# The shared JWT secret (for the Engine API), downloaded from the enclave.
jwt_tmp=$(mktemp -d)
if kurtosis files download "$ENCLAVE" jwt_file "$jwt_tmp" >/dev/null 2>&1; then
  secret=$(cat "$jwt_tmp"/* 2>/dev/null | tr -d '[:space:]')
  [ -n "$secret" ] && echo "export DISSENSUS_JWT_SECRET=\"$secret\""
fi
rm -rf "$jwt_tmp"
