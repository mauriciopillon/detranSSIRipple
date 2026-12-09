#!/usr/bin/env bash
# Teste do channel da emissao com o DetranEmissor, com pacotes SolicitaEmissaoCRLV
# enviados direto pelo cc_ibc:
#   1. solicitacao valida -> PENDENTE no contrato e sem ack (ack adiado), mesmo
#      depois de um relay-acknowledgements; confirmacao feita a mao com a
#      conta do Detran (confirmarEmissaoSemRevogar: o teste nao revoga CRLV
#      real) -> o relayer leva o ack escrito nessa transacao posterior
#      ao cc_ibc (ACK + AckRecebido)
#   2. CredDef desconhecida -> aceita mesmo assim (pago: sem recusa por regra
#      de negocio; DIDs e CredDef sao conferidos na AuthN/Z), confirmada a mao
#   3. pedido repetido (defeito do pacote) -> recusa na chegada, ack na hora
# Uso: ./teste_canal_emissao.sh   (make indy-deploy-emissor, channel-emissao e
#      detran-artefatos)

set -euo pipefail

TEST_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$TEST_DIR/../env.sh"

PROJETO="$(cd "$TEST_DIR/../../../.." && pwd)"
PORTA="${PORTA:-emissao}"
MSG_PATH_NAME="${MSG_PATH_NAME:-fabric_detran-indy_besu-emissao}"
INDY_RPC="${INDY_RPC:-http://127.0.0.1:8645}"
DEPLOY_FILE="${DEPLOY_FILE:-$PROJETO/indy-besu/deployments/indy_besu.json}"
# artefatos do Detran pelo servico (na baia, em outra maquina)
SERVICO="${SERVICO:-http://127.0.0.1:8080}"
# chave de desenvolvimento da conta do Detran (CHAVE_DETRAN em credenciais/src/detran.rs)
DETRAN_PRIVATE_KEY="${DETRAN_PRIVATE_KEY:-0xae6ae8e5ccbfb04590405997ee2d52d2b330726137b875053c36d94e974d162f}"
LOG="${LOG:-$RLY_HOME/teste_canal_emissao.log}"
SUFIXO="$(date +%H%M%S)"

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
if ! ARTEFATOS="$(curl -sf "$SERVICO/artefatos")"; then
	errorln "Artefatos do Detran indisponiveis em $SERVICO: rode make up-servico e make detran-artefatos"
	exit 1
fi
DID_DETRAN="$(jq -r .did <<<"$ARTEFATOS")"
CD_CRLV="$(jq -r '.credenciais[] | select(.nome == "CRLV") | .credDef.id' <<<"$ARTEFATOS")"

# envia a mensagem pelo cc_ibc e imprime a sequencia
enviar() {
	local seq b64 ts
	seq="$(cc_query cc_ibc "{\"function\":\"QueryNextSequenceSend\",\"Args\":[\"$PORTA\",\"$CANAL\"]}")"
	b64="$(printf '%s' "$1" | base64 -w0)"
	ts=$((($(date +%s) + 600) * 1000000000))
	cc_invoke cc_ibc "{\"function\":\"SendPacket\",\"Args\":[\"$PORTA\",\"$CANAL\",\"$b64\",\"$ts\"]}"
	echo "$seq"
}

relay_pacotes() {
	"${RLY[@]}" tx relay "$MSG_PATH_NAME" >>"$LOG" 2>&1
}

relay_acks() {
	"${RLY[@]}" tx relay-acknowledgements "$MSG_PATH_NAME" >>"$LOG" 2>&1
}

query_ack() {
	cc_query cc_ibc "{\"function\":\"QueryAck\",\"Args\":[\"$PORTA\",\"$CANAL\",\"$1\"]}"
}

ack_de() {
	jq -r '.ack // empty' <<<"$(query_ack "$1")" | base64 -d
}

situacao() {
	cast call "$EMISSOR" 'situacao(string)(uint8)' "$1" --rpc-url "$INDY_RPC"
}

# confirmacao com a conta do Detran (a indy_besu cobra gas 0 e a conta nao tem
# saldo), sem revogacao: as CRLVs dos pacotes deste teste nao existem
confirmar() {
	cast send "$EMISSOR" 'confirmarEmissaoSemRevogar(string,string)' "$1" "$2" \
		--private-key "$DETRAN_PRIVATE_KEY" --legacy --gas-price 0 --rpc-url "$INDY_RPC" >>"$LOG" 2>&1
}

# Uso: pacote <pedido> <did comprador> <credDef>
pacote() {
	jq -cn --arg id "$1" --arg comp "$2" --arg cd "$3" --arg vend "$DID_DETRAN" --arg placa "T34$SUFIXO" '{
		pedidoID: $id, placa: $placa, didVendedor: $vend, didComprador: $comp,
		crlvAnterior: "crlv-anterior", credDefCRLV: $cd}'
}

: >"$LOG"

if relayer_em_container; then
	detail "Parando o relayer em container durante o teste..."
	docker stop relayer_fabric_indy >/dev/null
	trap 'detail "Religando o relayer em container..."; docker start relayer_fabric_indy >/dev/null' EXIT
fi
infoln "Teste do DetranEmissor $EMISSOR ($PORTA/$CANAL, log em $LOG)"
confere "conta do emissor" "$(cast call "$EMISSOR" 'emissor()(address)' --rpc-url "$INDY_RPC")" \
	"$(cast wallet address "$DETRAN_PRIVATE_KEY")"

COMPRADOR="did:ethr:$(cast wallet new --json | jq -r '.[0].address' | tr 'A-F' 'a-f')"

infoln "Caso 1: solicitacao aceita, ack adiado ate o confirmarEmissao"
PEDIDO="TRF-T34-$SUFIXO"
SEQ="$(enviar "$(pacote "$PEDIDO" "$COMPRADOR" "$CD_CRLV")")"
relay_pacotes
confere "situacao no contrato (1 = PENDENTE)" "$(situacao "$PEDIDO")" "1"
relay_acks
confere "sem ack antes da confirmacao" "$(jq -r .estado <<<"$(query_ack "$SEQ")")" "PENDENTE"

detail "confirmarEmissao com a conta do Detran"
confirmar "$PEDIDO" "crlv-nova-$SUFIXO"
confere "situacao no contrato (2 = CONFIRMADA)" "$(situacao "$PEDIDO")" "2"
relay_acks
confere "estado do pacote" "$(jq -r .estado <<<"$(query_ack "$SEQ")")" "ACK"
ACK="$(ack_de "$SEQ")"
detail "ack: $ACK"
confere "ack" "$ACK" "{\"ok\":true,\"motivo\":\"\",\"pedidoID\":\"$PEDIDO\",\"idCRLV\":\"crlv-nova-$SUFIXO\",\"hashCredDef\":\"$(cast keccak "$CD_CRLV")\"}"
confere_evento "AckRecebido {\"porta\":\"$PORTA\",\"canal\":\"$CANAL\",\"sequencia\":$SEQ}"

infoln "Caso 2: CredDef desconhecida aceita (sem recusa por regra de negocio)"
PEDIDO2="TRF-T34B-$SUFIXO"
CD_X="$DID_DETRAN/anoncreds/v0/CLAIM_DEF/$DID_DETRAN:CRLV:9.9/detran"
SEQ2="$(enviar "$(pacote "$PEDIDO2" "$COMPRADOR" "$CD_X")")"
relay_pacotes
relay_acks
confere "situacao no contrato (1 = PENDENTE)" "$(situacao "$PEDIDO2")" "1"
confere "sem ack antes da confirmacao" "$(jq -r .estado <<<"$(query_ack "$SEQ2")")" "PENDENTE"
confirmar "$PEDIDO2" "crlv-x-$SUFIXO"
relay_acks
confere "ack" "$(ack_de "$SEQ2")" \
	"{\"ok\":true,\"motivo\":\"\",\"pedidoID\":\"$PEDIDO2\",\"idCRLV\":\"crlv-x-$SUFIXO\",\"hashCredDef\":\"$(cast keccak "$CD_X")\"}"

infoln "Caso 3: pedido repetido (defeito do pacote), recusa com ack na hora"
SEQ3="$(enviar "$(pacote "$PEDIDO" "$COMPRADOR" "$CD_CRLV")")"
relay_pacotes
relay_acks
confere "situacao continua (2 = CONFIRMADA)" "$(situacao "$PEDIDO")" "2"
confere "ack" "$(ack_de "$SEQ3")" \
	"{\"ok\":false,\"motivo\":\"pedido $PEDIDO ja recebido\",\"pedidoID\":\"$PEDIDO\",\"idCRLV\":\"\",\"hashCredDef\":\"\"}"
confere "recusarEmissao nao existe mais" \
	"$(cast call "$EMISSOR" 'recusarEmissao(string,string)' "$PEDIDO" "x" --from "$(cast wallet address "$DETRAN_PRIVATE_KEY")" --rpc-url "$INDY_RPC" >/dev/null 2>&1 && echo existe || echo removido)" "removido"

fim_do_teste "Todos os casos conferem."
