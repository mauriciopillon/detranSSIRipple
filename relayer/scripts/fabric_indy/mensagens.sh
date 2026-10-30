#!/usr/bin/env bash
# Abre o channel de mensagens 

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/env.sh"

MSG_PATH_FILE="${MSG_PATH_FILE:-$SCRIPT_DIR/../../configs/path/fabric_detran_indy_verifier_path.json}"
MSG_PATH_NAME="${MSG_PATH_NAME:-fabric_detran-indy_besu-detran}"

# pode rodar de novo: nao registra o path duas vezes nem reabre um channel aberto
PATH_ATUAL="$("${RLY[@]}" paths list --json 2>/dev/null | jq -c --arg p "$MSG_PATH_NAME" '.[$p] // empty')"

if [[ -z "$PATH_ATUAL" ]]; then
	infoln "Registrando path de mensagens ($MSG_PATH_NAME)..."
	"${RLY[@]}" paths add "$FABRIC_CHAIN_ID" "$INDY_CHAIN_ID" "$MSG_PATH_NAME" --file="$MSG_PATH_FILE"
	successln "Path registrado."
fi

if [[ -n "$PATH_ATUAL" && -n "$(jq -r '.src["channel-id"] // empty' <<<"$PATH_ATUAL")" ]]; then
	successln "Channel de $MSG_PATH_NAME ja aberto."
else
	infoln "Abrindo channel de mensagens..."
	retry 5 "${RLY[@]}" tx channel "$MSG_PATH_NAME"
	successln "Channel aberto."
fi

"${RLY[@]}" paths list --json | jq ".\"$MSG_PATH_NAME\""
