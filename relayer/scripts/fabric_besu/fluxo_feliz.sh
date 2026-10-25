#!/usr/bin/env bash
# Fluxo feliz da AuthN/Z contra o Besu:
#   Configurar -> registro dos DIDs e VCs no contrato -> CriarVeiculo ->
#   SolicitarTransferencia (ConsultaPartes por IBC) -> relayer (pacote e ack) ->
#   AvancarPedido
# Uso: ./fluxo_feliz.sh

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/env.sh"

BESU_DIR="$(cd "$SCRIPT_DIR/../../../besu" && pwd)"
PORTA="${PORTA:-detran}"
CONSULTA_PATH_NAME="${CONSULTA_PATH_NAME:-fabric_detran-besu_chain-consulta}"
LOG="${LOG:-$RLY_HOME/fluxo_feliz.log}"

# besu: dono do ConsultaPartesTeste (conta 0 do mnemonico do relayer)
RPC_URL="${RPC_URL:-http://127.0.0.1:8545}"
BESU_PK="${BESU_PK:-0xc87509a1c067bbde78beb793e6fa76530b6382a4c0241e5e4a9ec0a0f44dc0d3}"
DEPLOYMENTS="$BESU_DIR/deployments/$BESU_CHAIN_ID.json"

# dados do teste (ficticios)
DID_DETRAN="did:indybesu:detran"
DID_VENDEDOR="did:indybesu:vendedor"
DID_COMPRADOR="did:indybesu:comprador"
HASH_VENDEDOR="$(cast keccak "documento do DID do vendedor")"
HASH_COMPRADOR="$(cast keccak "documento do DID do comprador")"
SUFIXO="$(date +%H%M%S)"
PLACA="${PLACA:-T13${SUFIXO}}"
CNH_VENDEDOR="cnh-vendedor-$SUFIXO"
CNH_COMPRADOR="cnh-comprador-$SUFIXO"
CRLV="crlv-$PLACA"

source "$SCRIPT_DIR/fabric_utils.sh"

CANAL="${CANAL:-$(canal_do_path "$CONSULTA_PATH_NAME")}"
if [[ -z "$CANAL" ]]; then
	errorln "Path $CONSULTA_PATH_NAME sem channel no home do relayer: rode make channel-consulta"
	exit 1
fi
CONTAINER=0
relayer_em_container && CONTAINER=1

: >"$LOG"
infoln "Fluxo feliz da AuthN/Z ($PORTA/$CANAL, placa $PLACA, relayer em container: $CONTAINER, log em $LOG)"

infoln "Configurar (cc_transferencia)"
CONFIG="$(jq -cn --arg porta "$PORTA" --arg canal "$CANAL" --arg did "$DID_DETRAN" '{
	portaIBC: $porta, canalIndy: $canal, didDetran: $did, contaXRPLDetran: "rDetranTaxa",
	taxaDetran: "1000000", timeoutPacoteSeg: 600, prazoPagamentoSeg: 86400}')"
cc_invoke cc_transferencia "$(jq -cn --arg c "$CONFIG" '{function: "Configurar", Args: [$c]}')"
confere "canalIndy" "$(cc_query cc_transferencia '{"function":"ConsultarConfig","Args":[]}' | jq -r .canalIndy)" "$CANAL"

infoln "Registro dos DIDs e VCs no ConsultaPartesTeste (simula o Indy)"
APP="$(jq -r .consulta_partes "$DEPLOYMENTS")"
besu_send() {
	cast send "$APP" "$@" --rpc-url "$RPC_URL" --private-key "$BESU_PK" --legacy >>"$LOG" 2>&1
}
besu_send "setDID(string,bool,string)" "$DID_VENDEDOR" true "$HASH_VENDEDOR"
besu_send "setDID(string,bool,string)" "$DID_COMPRADOR" true "$HASH_COMPRADOR"
for vc in "$CNH_VENDEDOR" "$CNH_COMPRADOR" "$CRLV"; do
	besu_send "setVC(string,bool,string)" "$vc" true "$DID_DETRAN"
done
detail "contrato $APP: 2 DIDs e 3 VCs ativos, emitidos por $DID_DETRAN"

infoln "CriarVeiculo (cc_veiculo)"
cc_invoke cc_veiculo "$(jq -cn --arg p "$PLACA" --arg d "$DID_VENDEDOR" --arg c "$CRLV" \
	'{function: "CriarVeiculo", Args: [$p, "Gol", "2020", "Prata", $d, $c]}')"
confere "situacao" "$(cc_query cc_veiculo "{\"function\":\"GetVeiculo\",\"Args\":[\"$PLACA\"]}" | jq -r .situacao)" "Regular"

infoln "SolicitarTransferencia (cc_transferencia -> cc_veiculo e cc_ibc por C2C)"
CREDENCIAIS="$(jq -cn --arg v "$CNH_VENDEDOR" --arg c "$CNH_COMPRADOR" --arg l "$CRLV" \
	'[{id: $v, papel: "CNH_VENDEDOR"}, {id: $c, papel: "CNH_COMPRADOR"}, {id: $l, papel: "CRLV_VIGENTE"}]')"
solicitar() {
	cc_invoke cc_transferencia "$(jq -cn --arg p "$PLACA" --arg dv "$DID_VENDEDOR" --arg dc "$DID_COMPRADOR" \
		--arg hv "$HASH_VENDEDOR" --arg hc "$HASH_COMPRADOR" --arg cr "$CREDENCIAIS" \
		'{function: "SolicitarTransferencia", Args: [$p, $dv, $dc, $hv, $hc, $cr, "50000000000", "rVendedor", "rComprador"]}')"
}
SEQ="$(cc_query cc_ibc "{\"function\":\"QueryNextSequenceSend\",\"Args\":[\"$PORTA\",\"$CANAL\"]}")"
solicitar
PEDIDO="$(cc_query cc_transferencia "{\"function\":\"PedidoPorSequencia\",\"Args\":[\"$CANAL\",\"$SEQ\"]}")"
detail "pedido $PEDIDO, ConsultaPartes na sequencia $SEQ"
confere "estado do pedido" "$(cc_query cc_transferencia "{\"function\":\"ConsultarPedido\",\"Args\":[\"$PEDIDO\"]}" | jq -r .estado)" "AGUARDANDO_IDENTIDADE"
confere "situacao" "$(cc_query cc_veiculo "{\"function\":\"GetVeiculo\",\"Args\":[\"$PLACA\"]}" | jq -r .situacao)" "Em Transferência"
# com o container ligado o pacote pode ja ter sido entregue
if ((CONTAINER == 0)); then
	confere "ack antes do relay" "$(cc_query cc_ibc "{\"function\":\"QueryAck\",\"Args\":[\"$PORTA\",\"$CANAL\",\"$SEQ\"]}" | jq -r .estado)" "PENDENTE"
fi

infoln "Segunda reserva da mesma placa"
if solicitar; then
	errorln "a segunda SolicitarTransferencia deveria ser recusada"
	FALHAS=$((FALHAS + 1))
else
	confere "recusa" "$(grep -o 'VEICULO_RESERVADO' "$LOG" | tail -1)" "VEICULO_RESERVADO"
fi

infoln "Relayer: ConsultaPartes ao Besu e RespostaConsulta de volta"
if ((CONTAINER == 1)); then
	detail "relayer em container ligado: aguardando o pacote e o ack (ate 120s)"
else
	"${RLY[@]}" tx relay "$CONSULTA_PATH_NAME" >>"$LOG" 2>&1
	"${RLY[@]}" tx relay-acknowledgements "$CONSULTA_PATH_NAME" >>"$LOG" 2>&1
fi
ACK="$(esperar_ack "$PORTA" "$CANAL" "$SEQ")"
confere "ack depois do relay" "$(jq -r .estado <<<"$ACK")" "ACK"
confere_evento "AckRecebido {\"porta\":\"$PORTA\",\"canal\":\"$CANAL\",\"sequencia\":$SEQ}"
detail "RespostaConsulta: $(jq -r .ack <<<"$ACK" | base64 -d)"

infoln "AvancarPedido (cc_transferencia le o ack pelo QueryAck)"
cc_invoke cc_transferencia "{\"function\":\"AvancarPedido\",\"Args\":[\"$PEDIDO\"]}"
PEDIDO_JSON="$(cc_query cc_transferencia "{\"function\":\"ConsultarPedido\",\"Args\":[\"$PEDIDO\"]}")"
confere "estado do pedido" "$(jq -r .estado <<<"$PEDIDO_JSON")" "AGUARDANDO_PAGAMENTO"
detail "prazo de pagamento: $(jq -r .prazoPagamento <<<"$PEDIDO_JSON")"
confere "situacao" "$(cc_query cc_veiculo "{\"function\":\"GetVeiculo\",\"Args\":[\"$PLACA\"]}" | jq -r .situacao)" "Em Transferência"

fim_do_teste "Fluxo feliz confere."
