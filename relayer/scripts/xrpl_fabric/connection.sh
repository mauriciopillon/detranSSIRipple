#!/usr/bin/env bash
# Abre a connection IBC do pagamento entre a XRPLEVM e o Fabric.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/env.sh"

infoln "Abrindo connection..."
retry 5 "${RLY[@]}" tx connection "$PATH_NAME"
successln "Connection aberta."
