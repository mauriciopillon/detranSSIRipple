#!/usr/bin/env bash
# Abre o channel de mensagens 

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/env.sh"

MSG_PATH_FILE="${MSG_PATH_FILE:-$SCRIPT_DIR/../../configs/path/fabric_detran_besu_mock_path.json}"
MSG_PATH_NAME="${MSG_PATH_NAME:-fabric_detran-besu_chain-mock}"

infoln "Registrando path de mensagens ($MSG_PATH_NAME)..."
"${RLY[@]}" paths add "$FABRIC_CHAIN_ID" "$BESU_CHAIN_ID" "$MSG_PATH_NAME" --file="$MSG_PATH_FILE"
successln "Path registrado."

infoln "Abrindo channel de mensagens..."
retry 5 "${RLY[@]}" tx channel "$MSG_PATH_NAME"
successln "Channel aberto."

"${RLY[@]}" paths list --json | jq ".\"$MSG_PATH_NAME\""
