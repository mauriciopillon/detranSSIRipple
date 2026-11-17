#!/usr/bin/env bash
# Abre o channel fabric-events do pagamento (a porta do cc_ibc ja deve estar
# ligada com BindPortaMensagens).

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/env.sh"

infoln "Abrindo channel fabric-events..."
retry 5 "${RLY[@]}" tx channel "$PATH_NAME"
"${RLY[@]}" paths list --json | jq ".\"$PATH_NAME\""
successln "Channel aberto."
