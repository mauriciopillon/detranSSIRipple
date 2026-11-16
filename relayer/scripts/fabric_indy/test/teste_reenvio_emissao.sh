#!/usr/bin/env bash
# Reenvio do pedido de emissao expirado: o pagamento ja foi feito, entao a nova
# CRLV tem de sair mesmo que o pacote expire.
#   AuthN/Z -> relayer parado -> SimularPagamento com timeout curto -> prazo
#   passa -> relayer volta e leva o MsgTimeout ao Fabric (TIMEOUT, PacoteTimeout;
#   o DetranEmissor nunca recebeu o pedido) -> ReenviarEmissao manda o mesmo
#   pedido com outra sequencia (timeout longo) -> relayer e oraculo emitem ->
#   ConcluirTransferencia com o ack do novo pacote.
# Confere tambem que um segundo reenvio e recusado e que a nova CRLV saiu uma
# vez so. Com o front no ar, o backend pode reenviar e concluir antes do script.
# Uso: ./teste_reenvio_emissao.sh   (make channel-emissao, configurar-processo,
#      up-servico, up-oraculo e up-relayer)

set -euo pipefail

TEST_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$TEST_DIR/../../utils.sh"

PROJETO="$(cd "$TEST_DIR/../../../.." && pwd)"
SERVICO="${SERVICO:-http://127.0.0.1:8080}"
INDY_RPC="${INDY_RPC:-http://127.0.0.1:8645}"
LOG="${LOG:-${TMPDIR:-/tmp}/teste_reenvio_emissao.log}"
CARTEIRAS_DIR="$PROJETO/credenciais/dados/carteiras"
ORACULO_PID="${ORACULO_PID:-$PROJETO/credenciais/dados/oraculo.pid}"
CONFIGURAR="$PROJETO/fabric/identidades/configurar_processo.sh"
DEPLOYMENTS="$PROJETO/indy-besu/deployments/indy_besu.json"
RELAYER_CONTAINER="${RELAYER_CONTAINER:-relayer_fabric_indy}"
TIMEOUT_CURTO="${TIMEOUT_CURTO:-20}"
PRAZO_ACK_SEG="${PRAZO_ACK_SEG:-180}"

SUFIXO="$(date +%H%M%S)"
PLACA="${PLACA:-T41${SUFIXO}}"
VENDEDOR="re-vendedor-$SUFIXO"
COMPRADOR="re-comprador-$SUFIXO"

source "$TEST_DIR/fabric_utils.sh"

# falhe onde falhar: relayer de volta e timeout longo na config
restaurar() {
	docker start "$RELAYER_CONTAINER" >/dev/null 2>&1 || true
	"$CONFIGURAR" >>"$LOG" 2>&1 || true
	rm -f "$CARTEIRAS_DIR/$VENDEDOR.json" "$CARTEIRAS_DIR/$COMPRADOR.json"
}
trap restaurar EXIT

# Uso: chama <metodo> <caminho> [json]
chama() {
	curl -s -X "$1" "$SERVICO$2" -H 'Content-Type: application/json' ${3:+-d "$3"}
}

# prova da carteira no papel, como vai para o chaincode: {pedido, prova, assinatura}
prova() {
	local p r
	p="$(chama POST /pedidos "$(jq -cn --arg p "$2" --arg placa "$PLACA" '{papel: $p, placa: $placa}')")"
	r="$(chama POST /provar "$(jq -cn --arg c "$1" --argjson p "$(jq -c .pedido <<<"$p")" '{carteira: $c, pedido: $p}')")"
	jq -cn --arg id "$(jq -r .id <<<"$p")" --argjson r "$r" '{pedido: $id, prova: $r.prova, assinatura: $r.assinatura}'
}

pedido() {
	cc_query cc_transferencia "{\"function\":\"ConsultarPedido\",\"Args\":[\"$1\"]}"
}

query_ack() {
	cc_query cc_ibc "{\"function\":\"QueryAck\",\"Args\":[\"$PORTA\",\"$CANAL\",\"$1\"]}"
}

# espera o pacote sair de PENDENTE e imprime o QueryAck
esperar_pacote() {
	local fim=$((SECONDS + PRAZO_ACK_SEG)) res
	while true; do
		res="$(query_ack "$1")"
		if [[ "$(jq -r .estado <<<"$res")" != "PENDENTE" ]] || ((SECONDS >= fim)); then
			echo "$res"
			return
		fi
		sleep 3
	done
}

# Uso: esperar_campo <pedido> <filtro jq> <diferente de>
esperar_campo() {
	local fim=$((SECONDS + 30)) v
	while true; do
		v="$(pedido "$1" | jq -r "$2")"
		if [[ "$v" != "$3" ]] || ((SECONDS >= fim)); then
			echo "$v"
			return
		fi
		sleep 2
	done
}

: >"$LOG"
infoln "Reenvio do pedido de emissao expirado (placa $PLACA, timeout curto ${TIMEOUT_CURTO}s, log em $LOG)"

confere "servico no ar" "$(chama GET /saude | jq -r .ok)" "true"
confere "oraculo no ar" "$([[ -f "$ORACULO_PID" ]] && kill -0 "$(cat "$ORACULO_PID")" 2>/dev/null && echo sim || echo nao)" "sim"
confere "relayer em container" "$(relayer_em_container && echo sim || echo nao)" "sim"
CONFIG="$(cc_query cc_transferencia '{"function":"ConsultarConfig","Args":[]}')"
PORTA="$(jq -r .portaEmissao <<<"$CONFIG")"
CANAL="$(jq -r .canalEmissao <<<"$CONFIG")"
TIMEOUT_LONGO="$(jq -r .timeoutPacoteSeg <<<"$CONFIG")"
confere "channel da emissao configurado" "$([[ -n "$CANAL" ]] && echo sim || echo nao)" "sim"
EMISSOR="$(jq -r .detran_emissor "$DEPLOYMENTS")"
if ((FALHAS > 0)); then
	fim_do_teste ""
fi
detail "timeout da config: ${TIMEOUT_LONGO}s; DetranEmissor $EMISSOR"

infoln "AuthN/Z: carteiras, emissao, CriarVeiculo e SolicitarTransferencia"
DID_VENDEDOR="$(chama POST /carteiras "{\"nome\":\"$VENDEDOR\"}" | jq -r .did)"
DID_COMPRADOR="$(chama POST /carteiras "{\"nome\":\"$COMPRADOR\"}" | jq -r .did)"
chama POST /emitir "$(jq -cn --arg c "$VENDEDOR" '{tipo: "CNH", carteira: $c, valores: {categoria: "B", validade: "20310101"}}')" >/dev/null
CRLV="$(chama POST /emitir "$(jq -cn --arg c "$VENDEDOR" --arg p "$PLACA" '{tipo: "CRLV", carteira: $c, valores: {placa: $p, validade: "20271231"}}')" | jq -r .id)"
chama POST /emitir "$(jq -cn --arg c "$COMPRADOR" '{tipo: "CNH", carteira: $c, valores: {categoria: "AB", validade: "20300615"}}')" >/dev/null
cc_invoke cc_veiculo "$(jq -cn --arg p "$PLACA" --arg d "$DID_VENDEDOR" --arg c "$CRLV" \
	'{function: "CriarVeiculo", Args: [$p, "Gol", "2020", "Prata", $d, $c]}')"
cc_invoke cc_transferencia "$(jq -cn --arg p "$PLACA" --arg pv "$(prova "$VENDEDOR" vendedor)" --arg pc "$(prova "$COMPRADOR" comprador)" \
	'{function: "SolicitarTransferencia", Args: [$p, "ANONCREDS", $pv, $pc, "50000000000", "rVendedor", "rComprador"]}')"
PEDIDO="$(cc_query cc_transferencia '{"function":"ListarPedidos","Args":[]}' |
	jq -r --arg p "$PLACA" '[.[] | select(.placa == $p)][0].id // empty')"
detail "pedido $PEDIDO (vendedor $DID_VENDEDOR, comprador $DID_COMPRADOR, $CRLV)"

infoln "Relayer parado e pagamento com timeout curto"
docker stop "$RELAYER_CONTAINER" >/dev/null
TIMEOUT_PACOTE_SEG="$TIMEOUT_CURTO" "$CONFIGURAR" >>"$LOG" 2>&1
cc_invoke cc_transferencia "{\"function\":\"SimularPagamento\",\"Args\":[\"$PEDIDO\"]}"
ENVIO=$SECONDS
SEQ1="$(pedido "$PEDIDO" | jq -r .seqEmissao)"
# o reenvio (do script ou do backend) usa o timeout longo
"$CONFIGURAR" >>"$LOG" 2>&1
confere "pacote $SEQ1 pendente" "$(query_ack "$SEQ1" | jq -r .estado)" "PENDENTE"
sleep $((TIMEOUT_CURTO + 5 - (SECONDS - ENVIO) > 0 ? TIMEOUT_CURTO + 5 - (SECONDS - ENVIO) : 0))

infoln "Relayer de volta: timeout do pacote $SEQ1 (ate ${PRAZO_ACK_SEG}s)"
docker start "$RELAYER_CONTAINER" >/dev/null
confere "estado do pacote $SEQ1" "$(esperar_pacote "$SEQ1" | jq -r .estado)" "TIMEOUT"
confere_evento "PacoteTimeout {\"porta\":\"$PORTA\",\"canal\":\"$CANAL\",\"sequencia\":$SEQ1}"

infoln "ReenviarEmissao"
if [[ "$(pedido "$PEDIDO" | jq -r .seqEmissao)" == "$SEQ1" ]]; then
	cc_invoke cc_transferencia "{\"function\":\"ReenviarEmissao\",\"Args\":[\"$PEDIDO\"]}"
else
	detail "reenviado pelo backend do front"
fi
SEQ2="$(pedido "$PEDIDO" | jq -r .seqEmissao)"
confere "nova sequencia" "$([[ "$SEQ2" != "$SEQ1" ]] && echo sim || echo nao)" "sim"
confere "pedido pela nova sequencia" \
	"$(cc_query cc_transferencia "{\"function\":\"PedidoPorSequencia\",\"Args\":[\"$CANAL\",\"$SEQ2\"]}")" "$PEDIDO"
if cc_invoke cc_transferencia "{\"function\":\"ReenviarEmissao\",\"Args\":[\"$PEDIDO\"]}"; then
	errorln "o segundo reenvio deveria ser recusado"
	FALHAS=$((FALHAS + 1))
else
	confere "segundo reenvio recusado" "$(grep -oE 'SEM_TIMEOUT|ESTADO_INVALIDO' "$LOG" | tail -1 | sed 's/ESTADO_INVALIDO/SEM_TIMEOUT/')" "SEM_TIMEOUT"
fi

infoln "Relayer e oraculo: emissao pelo pacote $SEQ2 (ate ${PRAZO_ACK_SEG}s)"
RES="$(esperar_pacote "$SEQ2")"
confere "estado do pacote $SEQ2" "$(jq -r .estado <<<"$RES")" "ACK"
ACK="$(jq -r '.ack // empty' <<<"$RES" | base64 -d)"
detail "ack: $ACK"
CRLV_NOVA="$(jq -r .idCRLV <<<"$ACK")"
confere "ack ok" "$(jq -r .ok <<<"$ACK")" "true"
confere "pacote $SEQ1 continua expirado" "$(query_ack "$SEQ1" | jq -r .estado)" "TIMEOUT"
confere "DetranEmissor: pedido confirmado (2)" "$(cast call --rpc-url "$INDY_RPC" "$EMISSOR" "situacao(string)(uint8)" "$PEDIDO")" "2"

infoln "ConcluirTransferencia"
if [[ "$(pedido "$PEDIDO" | jq -r .estado)" == "AGUARDANDO_CRLV" ]]; then
	cc_invoke cc_transferencia "{\"function\":\"ConcluirTransferencia\",\"Args\":[\"$PEDIDO\"]}" ||
		detail "concluido pelo backend do front"
else
	detail "concluido pelo backend do front"
fi
confere "estado" "$(esperar_campo "$PEDIDO" .estado AGUARDANDO_CRLV)" "CONCLUIDO"
confere "veiculo (dono, CRLV)" \
	"$(cc_query cc_veiculo "{\"function\":\"GetVeiculo\",\"Args\":[\"$PLACA\"]}" | jq -r '"\(.didProprietario) \(.vcCRLVID)"')" \
	"$DID_COMPRADOR $CRLV_NOVA"
EMITIDAS="$(chama GET /emitidas)"
confere "CRLV anterior revogada" "$(jq -r --arg id "$CRLV" '.[] | select(.id == $id) | .revogada' <<<"$EMITIDAS")" "true"
confere "uma nova CRLV, na carteira do comprador" \
	"$(jq -c --arg c "$COMPRADOR" '[.[] | select(.tipo == "CRLV" and .carteira == $c) | {id, revogada}]' <<<"$EMITIDAS")" \
	"[{\"id\":\"$CRLV_NOVA\",\"revogada\":false}]"

fim_do_teste "Pedido de emissao expirado reenviado e transferencia concluida, com uma emissao so."
