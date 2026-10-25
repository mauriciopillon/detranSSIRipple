#!/usr/bin/env bash
# Teste de mensagens do cc_ibc contra o IBCMockApp
# (porta detran <-> porta mock, channel aberto por make channel-mock):
#   1. "mock packet data"        -> ACK de sucesso ({"result":...})
#   2. "mock failed packet data" -> ACK de erro ({"error":...})
#   3. timeout curto, relayer so roda depois do prazo -> TIMEOUT
# Uso: ./teste_mensagens.sh

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/env.sh"

PORTA="${PORTA:-detran}"
MSG_PATH_NAME="${MSG_PATH_NAME:-fabric_detran-besu_chain-mock}"
TIMEOUT_CURTO="${TIMEOUT_CURTO:-20}" # segundos do caso 3
LOG="${LOG:-$RLY_HOME/teste_mensagens.log}"

source "$SCRIPT_DIR/fabric_utils.sh"

CANAL="${CANAL:-$(canal_do_path "$MSG_PATH_NAME")}"
if [[ -z "$CANAL" ]]; then
	errorln "Path $MSG_PATH_NAME sem channel no home do relayer: rode make channel-mock"
	exit 1
fi

# envia a mensagem com timeout em segundos e imprime a sequencia
enviar() {
	local dados="$1" prazo="$2" seq b64 ts
	seq="$(cc_query cc_ibc "{\"function\":\"QueryNextSequenceSend\",\"Args\":[\"$PORTA\",\"$CANAL\"]}")"
	b64="$(printf '%s' "$dados" | base64 -w0)"
	ts=$((($(date +%s) + prazo) * 1000000000))
	cc_invoke cc_ibc "{\"function\":\"SendPacket\",\"Args\":[\"$PORTA\",\"$CANAL\",\"$b64\",\"$ts\"]}"
	echo "$seq"
}

query_ack() {
	cc_query cc_ibc "{\"function\":\"QueryAck\",\"Args\":[\"$PORTA\",\"$CANAL\",\"$1\"]}"
}

relay() {
	"${RLY[@]}" tx relay "$MSG_PATH_NAME" >>"$LOG" 2>&1
	"${RLY[@]}" tx relay-acknowledgements "$MSG_PATH_NAME" >>"$LOG" 2>&1
}

# confere estado e ack de uma sequencia e o evento emitido
confere_caso() {
	local seq="$1" estado="$2" ack="$3" evento="$4" res
	res="$(query_ack "$seq")"
	confere "seq $seq estado" "$(jq -r .estado <<<"$res")" "$estado"
	confere "seq $seq ack" "$(jq -r '.ack // empty' <<<"$res" | base64 -d)" "$ack"
	confere_evento "$evento {\"porta\":\"$PORTA\",\"canal\":\"$CANAL\",\"sequencia\":$seq}"
}

: >"$LOG"

if relayer_em_container; then
	detail "Parando o relayer em container durante o teste..."
	docker stop relayer_fabric_besu >/dev/null
	trap 'detail "Religando o relayer em container..."; docker start relayer_fabric_besu >/dev/null' EXIT
fi
infoln "Teste do app de mensagens ($PORTA/$CANAL, log em $LOG)"

infoln "Caso 1: ACK de sucesso"
seq="$(enviar "mock packet data" 600)"
confere "seq $seq antes do relay" "$(query_ack "$seq" | jq -r .estado)" "PENDENTE"
relay
confere_caso "$seq" "ACK" '{"result":"bW9jayBhY2tub3dsZWRnZW1lbnQ="}' "AckRecebido"

infoln "Caso 2: ACK de erro"
seq="$(enviar "mock failed packet data" 600)"
relay
confere_caso "$seq" "ACK" '{"error":"mock failed acknowledgement"}' "AckRecebido"

infoln "Caso 3: TIMEOUT (prazo de ${TIMEOUT_CURTO}s, relayer parado)"
seq="$(enviar "mock packet data" "$TIMEOUT_CURTO")"
confere "seq $seq antes do prazo" "$(query_ack "$seq" | jq -r .estado)" "PENDENTE"
detail "Aguardando o prazo passar..."
sleep $((TIMEOUT_CURTO + 5))
relay
confere_caso "$seq" "TIMEOUT" "" "PacoteTimeout"

fim_do_teste "Todos os casos conferem."
