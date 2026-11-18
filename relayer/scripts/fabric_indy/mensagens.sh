#!/usr/bin/env bash
# Abre o channel de mensagens 

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/env.sh"

MSG_PATH_FILE="${MSG_PATH_FILE:-$SCRIPT_DIR/../../configs/path/test/fabric_detran_indy_mock_path.json}"
MSG_PATH_NAME="${MSG_PATH_NAME:-fabric_detran-indy_besu-mock}"

# pode rodar de novo: nao registra o path duas vezes nem reabre um channel aberto
PATH_ATUAL="$("${RLY[@]}" paths list --json 2>/dev/null | jq -c --arg p "$MSG_PATH_NAME" '.[$p] // empty')"

if [[ -z "$PATH_ATUAL" ]]; then
	# client e connection vem do path do handshake: no cc_ibc os ids sao contadores
	# globais e mudam se outro handshake (o do pagamento) vier antes
	BASE="$("${RLY[@]}" paths list --json 2>/dev/null | jq -c --arg p "$PATH_NAME" '.[$p] // empty')"
	if [[ -z "$BASE" || -z "$(jq -r '.src["connection-id"] // empty' <<<"$BASE")" ]]; then
		errorln "Path $PATH_NAME sem connection: rode make handshake-fabric-indy"
		exit 1
	fi
	ARQ_PATH="$(mktemp)"
	trap 'rm -f "$ARQ_PATH"' EXIT
	jq --argjson b "$BASE" '
		.src["client-id"] = $b.src["client-id"] | .src["connection-id"] = $b.src["connection-id"] |
		.dst["client-id"] = $b.dst["client-id"] | .dst["connection-id"] = $b.dst["connection-id"]' \
		"$MSG_PATH_FILE" >"$ARQ_PATH"
	infoln "Registrando path de mensagens ($MSG_PATH_NAME, $(jq -r '"\(.src["client-id"])/\(.src["connection-id"]) <-> \(.dst["client-id"])/\(.dst["connection-id"])"' "$ARQ_PATH"))..."
	"${RLY[@]}" paths add "$FABRIC_CHAIN_ID" "$INDY_CHAIN_ID" "$MSG_PATH_NAME" --file="$ARQ_PATH"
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
