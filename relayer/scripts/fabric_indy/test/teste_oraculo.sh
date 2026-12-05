#!/usr/bin/env bash
# Teste do oraculo emissor com pacotes SolicitaEmissaoCRLV enviados direto pelo
# cc_ibc (sem o cc_transferencia):
#   1. CRLV do vendedor -> o oraculo revoga a anterior e grava o ack na mesma
#      transacao (evento do RevocationRegistry e do DetranEmissor no mesmo
#      recibo) e entrega a nova ao comprador; prova do vendedor com a CRLV
#      antiga recusada e prova do comprador com a nova aceita
#   2. oraculo fora do ar quando o pedido chega -> ao voltar, le os eventos
#      desde o bloco 0 e emite
#   3. comprador sem carteira (impedimento) -> o oraculo nao recusa: tenta de
#      novo com AVISO no log, sem revogar a anterior e sem ack; um outro pedido
#      chegado depois e emitido enquanto isso (a fila e por pedido); com a
#      carteira de volta, o pedido parado e emitido
# Nenhum pedido aceito recebe ack de recusa: o pagamento ja foi feito.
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
# RevocationRegistry do genesis da indy_besu
REGISTRO_REVOGACAO="0x0000000000000000000000000000000000002222"
CARTEIRAS_DIR="$PROJETO/credenciais/dados/carteiras"
LOG="${LOG:-$RLY_HOME/teste_oraculo.log}"
SUFIXO="$(date +%H%M%S)"
VENDEDOR="ora-vendedor-$SUFIXO"
COMPRADOR="ora-comprador-$SUFIXO"
SEM_CARTEIRA="ora-semcarteira-$SUFIXO"
VENDEDOR3="ora-vendedor3-$SUFIXO"
COMPRADOR3="ora-comprador3-$SUFIXO"
PLACA="T35$SUFIXO"
PLACA3="T3C$SUFIXO"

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
if ! oraculo_no_ar; then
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

relay_pacotes() {
	"${RLY[@]}" tx relay "$MSG_PATH_NAME" >>"$LOG" 2>&1
}

relay_acks() {
	"${RLY[@]}" tx relay-acknowledgements "$MSG_PATH_NAME" >>"$LOG" 2>&1
}

# espera o oraculo confirmar o pedido (situacao 2) e traz o ack
# Uso: esperar_confirmacao <pedido> [segundos]
esperar_confirmacao() {
	local fim=$((SECONDS + ${2:-90}))
	while [[ "$(situacao "$1")" == "1" ]] && ((SECONDS < fim)); do
		sleep 2
	done
	relay_acks
}

# entrega o pacote e espera a confirmacao
# Uso: entregar <pedido>
entregar() {
	relay_pacotes
	esperar_confirmacao "$1"
}

estado_ack() {
	cc_query cc_ibc "{\"function\":\"QueryAck\",\"Args\":[\"$PORTA\",\"$CANAL\",\"$1\"]}" | jq -r .estado
}

# tentativas do oraculo para o pedido com AVISO no log
avisos() {
	log_oraculo | grep -c "AVISO ao Detran: $1:" || true
}

ack_de() {
	cc_query cc_ibc "{\"function\":\"QueryAck\",\"Args\":[\"$PORTA\",\"$CANAL\",\"$1\"]}" | jq -r '.ack // empty' | base64 -d
}

# Uso: pacote <pedido> <did vendedor> <did comprador> <crlv anterior> [placa]
pacote() {
	jq -cn --arg id "$1" --arg vend "$2" --arg comp "$3" --arg crlv "$4" --arg cd "$CD_CRLV" --arg placa "${5:-$PLACA}" '{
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

# recibo da transacao que confirmou o pedido (tx no log do oraculo)
recibo_do_pedido() {
	local tx
	tx="$(log_oraculo | grep "$1 (seq" | grep -o "tx 0x[0-9a-f]*" | tail -1 | cut -c4-)"
	cast receipt "$tx" --json --rpc-url "$INDY_RPC"
}

# contratos que emitiram eventos no recibo, em minusculas
emissores_de_evento() {
	jq -c '[.logs[].address | ascii_downcase] | unique'
}

emitida() {
	chama GET /emitidas | jq -c --arg id "$1" '.[] | select(.id == $id) | {carteira, placa: .valores.placa, revogada}'
}

: >"$LOG"

if relayer_em_container; then
	detail "Parando o relayer em container durante o teste..."
	docker stop relayer_fabric_indy >/dev/null
	RELAYER_PARADO=1
fi
# falhe onde falhar: oraculo no ar e carteira de volta
restaurar() {
	[[ -f "$AUDITORIA/$SEM_CARTEIRA.json" ]] && mv "$AUDITORIA/$SEM_CARTEIRA.json" "$CARTEIRAS_DIR/"
	make -s -C "$PROJETO" up-oraculo >/dev/null 2>&1 || true
	if [[ -n "${RELAYER_PARADO:-}" ]]; then
		detail "Religando o relayer em container..."
		docker start relayer_fabric_indy >/dev/null
	fi
	rm -rf "$AUDITORIA"
}
AUDITORIA="$(mktemp -d)"
trap restaurar EXIT

infoln "Teste do oraculo com o DetranEmissor $EMISSOR ($PORTA/$CANAL, log em $LOG)"
confere "servico no ar" "$(chama GET /saude | jq -r .ok)" "true"
CD_CRLV="$(chama GET /artefatos | jq -r '.credenciais[] | select(.nome == "CRLV") | .credDef.id')"

infoln "Carteiras e credenciais pelo servico (placa $PLACA)"
DID_VENDEDOR="$(chama POST /carteiras "{\"nome\":\"$VENDEDOR\"}" | jq -r .did)"
DID_COMPRADOR="$(chama POST /carteiras "{\"nome\":\"$COMPRADOR\"}" | jq -r .did)"
DID_SEM_CARTEIRA="$(chama POST /carteiras "{\"nome\":\"$SEM_CARTEIRA\"}" | jq -r .did)"
DID_VENDEDOR3="$(chama POST /carteiras "{\"nome\":\"$VENDEDOR3\"}" | jq -r .did)"
DID_COMPRADOR3="$(chama POST /carteiras "{\"nome\":\"$COMPRADOR3\"}" | jq -r .did)"
chama POST /emitir "$(jq -cn --arg c "$VENDEDOR" '{tipo: "CNH", carteira: $c, valores: {categoria: "B", validade: "20310101"}}')" >/dev/null
chama POST /emitir "$(jq -cn --arg c "$COMPRADOR" '{tipo: "CNH", carteira: $c, valores: {categoria: "AB", validade: "20300615"}}')" >/dev/null
CRLV_ANTERIOR="$(chama POST /emitir "$(jq -cn --arg c "$VENDEDOR" --arg p "$PLACA" \
	'{tipo: "CRLV", carteira: $c, valores: {placa: $p, validade: "20271231"}}')" | jq -r .id)"
CRLV3="$(chama POST /emitir "$(jq -cn --arg c "$VENDEDOR3" --arg p "$PLACA3" \
	'{tipo: "CRLV", carteira: $c, valores: {placa: $p, validade: "20280630"}}')" | jq -r .id)"
confere "prova do vendedor antes" "$(veredito_vendedor "$VENDEDOR" | jq -r '.valida // false')" "true"

infoln "Caso 1: revoga $CRLV_ANTERIOR e emite a nova ao comprador"
PEDIDO="TRF-T35-$SUFIXO"
SEQ="$(enviar "$(pacote "$PEDIDO" "$DID_VENDEDOR" "$DID_COMPRADOR" "$CRLV_ANTERIOR")")"
entregar "$PEDIDO"
confere "situacao no contrato (2 = CONFIRMADA)" "$(situacao "$PEDIDO")" "2"
ACK="$(ack_de "$SEQ")"
detail "ack: $ACK"
CRLV_NOVA="$(jq -r .idCRLV <<<"$ACK")"
confere "ack ok" "$(jq -r .ok <<<"$ACK")" "true"
confere "hash da CredDef no ack" "$(jq -r .hashCredDef <<<"$ACK")" "$(cast keccak "$CD_CRLV")"
RECIBO="$(recibo_do_pedido "$PEDIDO")"
EVENTOS="$(emissores_de_evento <<<"$RECIBO")"
detail "contratos com evento na tx do ack: $EVENTOS"
confere "revogacao na tx do ack (RevocationRegistry)" "$(jq --arg r "$REGISTRO_REVOGACAO" 'index($r) != null' <<<"$EVENTOS")" "true"
confere "ack na mesma tx (DetranEmissor)" "$(jq --arg e "${EMISSOR,,}" 'index($e) != null' <<<"$EVENTOS")" "true"
confere "CRLV anterior" "$(emitida "$CRLV_ANTERIOR")" "{\"carteira\":\"$VENDEDOR\",\"placa\":\"$PLACA\",\"revogada\":true}"
confere "CRLV nova ($CRLV_NOVA)" "$(emitida "$CRLV_NOVA")" "{\"carteira\":\"$COMPRADOR\",\"placa\":\"$PLACA\",\"revogada\":false}"
confere "prova do vendedor com a CRLV antiga" "$(veredito_vendedor "$VENDEDOR" | jq -r '.valida // false')" "false"
confere "prova do comprador com a CRLV nova" "$(veredito_vendedor "$COMPRADOR" | jq -r '.valida // false')" "true"
confere_evento "AckRecebido {\"porta\":\"$PORTA\",\"canal\":\"$CANAL\",\"sequencia\":$SEQ}"

infoln "Caso 2: oraculo fora do ar quando o pedido chega (o comprador devolve a placa)"
make -s -C "$PROJETO" down-oraculo
PEDIDO2="TRF-T35B-$SUFIXO"
SEQ2="$(enviar "$(pacote "$PEDIDO2" "$DID_COMPRADOR" "$DID_VENDEDOR" "$CRLV_NOVA")")"
relay_pacotes
sleep 6
confere "sem oraculo: situacao (1 = PENDENTE)" "$(situacao "$PEDIDO2")" "1"
make -s -C "$PROJETO" up-oraculo >/dev/null 2>&1
esperar_confirmacao "$PEDIDO2"
confere "oraculo de volta: situacao (2 = CONFIRMADA)" "$(situacao "$PEDIDO2")" "2"
ACK2="$(ack_de "$SEQ2")"
CRLV_VOLTA="$(jq -r .idCRLV <<<"$ACK2")"
confere "ack ok" "$(jq -r .ok <<<"$ACK2")" "true"
confere "CRLV $CRLV_VOLTA de volta ao vendedor" "$(emitida "$CRLV_VOLTA")" "{\"carteira\":\"$VENDEDOR\",\"placa\":\"$PLACA\",\"revogada\":false}"

infoln "Caso 3: comprador sem carteira (impedimento) nao segura outro pedido"
mv "$CARTEIRAS_DIR/$SEM_CARTEIRA.json" "$AUDITORIA/"
PEDIDO3="TRF-T35C-$SUFIXO"
SEQ3="$(enviar "$(pacote "$PEDIDO3" "$DID_VENDEDOR" "$DID_SEM_CARTEIRA" "$CRLV_VOLTA")")"
relay_pacotes
FIM=$((SECONDS + 60))
while (($(avisos "$PEDIDO3") < 2)) && ((SECONDS < FIM)); do
	sleep 2
done
confere "tentativas com AVISO no log (2 ou mais)" "$(($(avisos "$PEDIDO3") >= 2 ? 1 : 0))" "1"
detail "$(log_oraculo | grep "AVISO ao Detran: $PEDIDO3:" | tail -1)"
PEDIDO4="TRF-T35D-$SUFIXO"
SEQ4="$(enviar "$(pacote "$PEDIDO4" "$DID_VENDEDOR3" "$DID_COMPRADOR3" "$CRLV3" "$PLACA3")")"
entregar "$PEDIDO4"
confere "outro pedido emitido enquanto isso (2 = CONFIRMADA)" "$(situacao "$PEDIDO4")" "2"
confere "ack do outro pedido" "$(ack_de "$SEQ4" | jq -r .ok)" "true"
confere "pedido parado: situacao (1 = PENDENTE)" "$(situacao "$PEDIDO3")" "1"
confere "pedido parado: sem ack de recusa" "$(estado_ack "$SEQ3")" "PENDENTE"
confere "CRLV anterior do pedido parado continua valida" "$(emitida "$CRLV_VOLTA" | jq -r .revogada)" "false"

detail "carteira do comprador de volta"
mv "$AUDITORIA/$SEM_CARTEIRA.json" "$CARTEIRAS_DIR/"
esperar_confirmacao "$PEDIDO3" 120
confere "pedido parado emitido (2 = CONFIRMADA)" "$(situacao "$PEDIDO3")" "2"
ACK3="$(ack_de "$SEQ3")"
confere "ack ok" "$(jq -r .ok <<<"$ACK3")" "true"
confere "CRLV $(jq -r .idCRLV <<<"$ACK3") na carteira do comprador" \
	"$(emitida "$(jq -r .idCRLV <<<"$ACK3")" | jq -r .carteira)" "$SEM_CARTEIRA"
confere "CRLV anterior revogada so agora" "$(emitida "$CRLV_VOLTA" | jq -r .revogada)" "true"

for c in "$VENDEDOR" "$COMPRADOR" "$SEM_CARTEIRA" "$VENDEDOR3" "$COMPRADOR3"; do
	rm -f "$CARTEIRAS_DIR/$c.json"
done
fim_do_teste "Todos os casos conferem."
