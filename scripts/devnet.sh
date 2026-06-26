#!/usr/bin/env bash
#
# Boot the Kurtosis differential-testing devnet on a Colima Docker backend.
#
# Why this wrapper exists: Kurtosis bind-mounts the Docker socket into its own
# helper containers *using the DOCKER_HOST path*, so that path must be valid both
# on the macOS host AND inside the Colima VM. The only path that satisfies both
# is /var/run/docker.sock — so we symlink Colima's socket there (needs sudo once
# per boot, since /var/run is tmpfs and root-owned) and point DOCKER_HOST at it.
#
# Usage:
#     ./scripts/devnet.sh            # boot enclave "dissensus"
#     ./scripts/devnet.sh up         # same
#     ./scripts/devnet.sh down       # tear the enclave down
#
set -euo pipefail

ENCLAVE="dissensus"
CMD="${1:-up}"
COLIMA_SOCK="$HOME/.colima/default/docker.sock"

if [ ! -S "$COLIMA_SOCK" ]; then
  echo "Colima isn't running. Start it with:" >&2
  echo "    colima start --cpu 6 --memory 10 --disk 60" >&2
  exit 1
fi

# Ensure the standard socket path points at Colima's socket.
if [ ! -e /var/run/docker.sock ]; then
  echo "Linking /var/run/docker.sock -> $COLIMA_SOCK (sudo, once per boot)…"
  sudo ln -sf "$COLIMA_SOCK" /var/run/docker.sock
fi

export DOCKER_HOST="unix:///var/run/docker.sock"

case "$CMD" in
  up)
    kurtosis run --enclave "$ENCLAVE" \
      github.com/ethpandaops/ethereum-package \
      --args-file "$(dirname "$0")/../devnet/network_params.yaml"
    echo
    echo "Devnet up. Wire Dissensus to it with:"
    echo "    eval \"\$($(dirname "$0")/ports.sh $ENCLAVE)\""
    ;;
  down)
    kurtosis enclave rm -f "$ENCLAVE"
    ;;
  *)
    echo "usage: $0 [up|down]" >&2
    exit 1
    ;;
esac
