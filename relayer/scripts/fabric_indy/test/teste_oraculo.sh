#!/usr/bin/env bash
# Teste do oraculo emissor com pacotes SolicitaEmissaoCRLV enviados direto pelo
# cc_ibc (sem o cc_transferencia):
#   1. CRLV do vendedor -> o oraculo revoga a anterior, emite a nova ao
#      comprador e grava o ack; prova do vendedor com a CRLV antiga recusada e
#      prova do comprador com a nova aceita
#   2. CRLV anterior inexistente -> o oraculo recusa e grava o ack ok=false
# Uso: ./teste_oraculo.sh   (make channel-emissao, configurar-processo,
#      up-servico e up-oraculo)

set -euo pipefail

TEST_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$TEST_DIR/../env.sh"

PROJETO="$(cd "$TEST_DIR/../../../.." && pwd)"
PORTA="${PORTA:-emissao}"
MSG_PATH_NAME="${MSG_PATH_NAME:-fabric_detran-indy_besu-emissao}"
SERVICO="${SERVICO:-http://127.0.0.1:8080}"
INDY_RPC="${INDY_RPC:-http://127.0.0.1:8645}"
DEPLOY_FILE="${DEPLOY_FILE:-$PROJETO/indy-besu/deployments/indy_besu.json}"
ORACULO_PID="${ORACULO_PID:-$PROJETO/credenciais/dados/oraculo.pid}"
LOG="${LOG:-$RLY_HOME/teste_oraculo.log}"
SUFIXO="$(date +%H%M%S)"
VENDEDOR="ora-vendedor-$SUFIXO"
COMPRADOR="ora-comprador-$SUFIXO"
PLACA="T35$SUFIXO"

source "$TEST_DIR/fabric_utils.sh"

CANAL="${CANAL:-$(canal_do_path "$MSG_PATH_NAME")}"
if [[ -z "$CANAL" ]]; then
	errorln "Path $MSG_PATH_NAME sem channel no home do relayer: rode make channel-emissao"
	exit 1
fi
EMISSOR="$(jq -r '.detran_emissor // empty' "$DEPLOY_FILE" 2>/dev/null || true)"
if [[ -z "$EMISSOR" ]]; then
	errorln "DetranEmissor fora de $DEPLOY_FILE: rode make indy-deploy-emissor"
	exit 1
fi
if ! { [[ -f "$ORACULO_PID" ]] && kill -0 "$(cat "$ORACULO_PID")" 2>/dev/null; }; then
	errorln "Oraculo fora do ar: rode make up-oraculo"
	exit 1
fi

# Uso: chama <metodo> <caminho> [json]
chama() {
	curl -s -X "$1" "$SERVICO$2" -H 'Content-Type: application/json' ${3:+-d "$3"}
}

# envia a mensagem pelo cc_ibc e imprime a sequencia
enviar() {
	local seq b64 ts
	seq="$(cc_query cc_ibc "{\"function\":\"QueryNextSequenceSend\",\"Args\":[\"$PORTA\",\"$CANAL\"]}")"
	b64="$(printf '%s' "$1" | base64 -w0)"
	ts=$((($(date +%s) + 600) * 1000000000))
	cc_invoke cc_ibc "{\"function\":\"SendPacket\",\"Args\":[\"$PORTA\",\"$CANAL\",\"$b64\",\"$ts\"]}"
	echo "$seq"
}

situacao() {
	cast call "$EMISSOR" 'situacao(string)(uint8)' "$1" --rpc-url "$INDY_RPC"
}

# entrega o pacote, espera o oraculo atender (situacao 2 ou 3) e traz o ack
# Uso: entregar <pedido> <sequencia>
entregar() {
	local fim=$((SECONDS + 90))
	"${RLY[@]}" tx relay "$MSG_PATH_NAME" >>"$LOG" 2>&1
	while [[ "$(situacao "$1")" == "1" ]] && ((SECONDS < fim)); do
		sleep 2
	done
	"${RLY[@]}" tx relay-acknowledgements "$MSG_PATH_NAME" >>"$LOG" 2>&1
}

ack_de() {
	cc_query cc_ibc "{\"function\":\"QueryAck\",\"Args\":[\"$PORTA\",\"$CANAL\",\"$1\"]}" | jq -r '.ack // empty' | base64 -d
}

# Uso: pacote <pedido> <did vendedor> <did comprador> <crlv anterior>
pacote() {
	jq -cn --arg id "$1" --arg vend "$2" --arg comp "$3" --arg crlv "$4" --arg cd "$CD_CRLV" --arg placa "$PLACA" '{
		pedidoID: $id, placa: $placa, didVendedor: $vend, didComprador: $comp,
		crlvAnterior: $crlv, credDefCRLV: $cd}'
}

# veredito do servico para a carteira provando como vendedor da placa; sem
# prova possivel, imprime o erro
veredito_vendedor() {
	local p r
	p="$(chama POST /pedidos "$(jq -cn --arg placa "$PLACA" '{papel: "vendedor", placa: $placa}')")"
	r="$(chama POST /provar "$(jq -cn --arg c "$1" --argjson p "$(jq -c .pedido <<<"$p")" '{carteira: $c, pedido: $p}')")"
	if [[ "$(jq -r '.prova // empty' <<<"$r")" == "" ]]; then
		echo "$r"
		return
	fi
	chama POST /verificar "$(jq -cn --arg id "$(jq -r .id <<<"$p")" --argjson prova "$(jq -c .prova <<<"$r")" \
		--arg a "$(jq -r .assinatura <<<"$r")" '{pedido: $id, prova: $prova, assinatura: $a}')"
}

emitida() {
	chama GET /emitidas | jq -c --arg id "$1" '.[] | select(.id == $id) | {carteira, placa: .valores.placa, revogada}'
}

: >"$LOG"

if relayer_em_container; then
	detail "Parando o relayer em container durante o teste..."
	docker stop relayer_fabric_indy >/dev/null
	trap 'detail "Religando o relayer em container..."; docker start relayer_fabric_indy >/dev/null' EXIT
fi
infoln "Teste do oraculo com o DetranEmissor $EMISSOR ($PORTA/$CANAL, log em $LOG)"
confere "servico no ar" "$(chama GET /saude | jq -r .ok)" "true"
CD_CRLV="$(chama GET /artefatos | jq -r '.credenciais[] | select(.nome == "CRLV") | .credDef.id')"

infoln "Carteiras e credenciais pelo servico (placa $PLACA)"
DID_VENDEDOR="$(chama POST /carteiras "{\"nome\":\"$VENDEDOR\"}" | jq -r .did)"
DID_COMPRADOR="$(chama POST /carteiras "{\"nome\":\"$COMPRADOR\"}" | jq -r .did)"
chama POST /emitir "$(jq -cn --arg c "$VENDEDOR" '{tipo: "CNH", carteira: $c, valores: {categoria: "B", validade: "20310101"}}')" >/dev/null
chama POST /emitir "$(jq -cn --arg c "$COMPRADOR" '{tipo: "CNH", carteira: $c, valores: {categoria: "AB", validade: "20300615"}}')" >/dev/null
CRLV_ANTERIOR="$(chama POST /emitir "$(jq -cn --arg c "$VENDEDOR" --arg p "$PLACA" \
	'{tipo: "CRLV", carteira: $c, valores: {placa: $p, validade: "20271231"}}')" | jq -r .id)"
confere "prova do vendedor antes" "$(veredito_vendedor "$VENDEDOR" | jq -r '.valida // false')" "true"

infoln "Caso 1: revoga $CRLV_ANTERIOR e emite a nova ao comprador"
PEDIDO="TRF-T35-$SUFIXO"
SEQ="$(enviar "$(pacote "$PEDIDO" "$DID_VENDEDOR" "$DID_COMPRADOR" "$CRLV_ANTERIOR")")"
entregar "$PEDIDO" "$SEQ"
confere "situacao no contrato (2 = CONFIRMADA)" "$(situacao "$PEDIDO")" "2"
ACK="$(ack_de "$SEQ")"
detail "ack: $ACK"
CRLV_NOVA="$(jq -r .idCRLV <<<"$ACK")"
confere "ack ok" "$(jq -r .ok <<<"$ACK")" "true"
confere "hash da CredDef no ack" "$(jq -r .hashCredDef <<<"$ACK")" "$(cast keccak "$CD_CRLV")"
confere "CRLV anterior" "$(emitida "$CRLV_ANTERIOR")" "{\"carteira\":\"$VENDEDOR\",\"placa\":\"$PLACA\",\"revogada\":true}"
confere "CRLV nova ($CRLV_NOVA)" "$(emitida "$CRLV_NOVA")" "{\"carteira\":\"$COMPRADOR\",\"placa\":\"$PLACA\",\"revogada\":false}"
confere "prova do vendedor com a CRLV antiga" "$(veredito_vendedor "$VENDEDOR" | jq -r '.valida // false')" "false"
confere "prova do comprador com a CRLV nova" "$(veredito_vendedor "$COMPRADOR" | jq -r '.valida // false')" "true"
confere_evento "AckRecebido {\"porta\":\"$PORTA\",\"canal\":\"$CANAL\",\"sequencia\":$SEQ}"

infoln "Caso 2: CRLV anterior inexistente"
PEDIDO2="TRF-T35B-$SUFIXO"
SEQ2="$(enviar "$(pacote "$PEDIDO2" "$DID_VENDEDOR" "$DID_COMPRADOR" "CRLV-999")")"
entregar "$PEDIDO2" "$SEQ2"
confere "situacao no contrato (3 = RECUSADA)" "$(situacao "$PEDIDO2")" "3"
confere "ack" "$(ack_de "$SEQ2")" \
	"{\"ok\":false,\"motivo\":\"CRLV-999 nao foi emitida pelo Detran\",\"pedidoID\":\"$PEDIDO2\",\"idCRLV\":\"\",\"hashCredDef\":\"\"}"

rm -f "$PROJETO/credenciais/dados/carteiras/$VENDEDOR.json" "$PROJETO/credenciais/dados/carteiras/$COMPRADOR.json"
fim_do_teste "Todos os casos conferem."
