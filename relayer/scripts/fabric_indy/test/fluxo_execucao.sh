#!/usr/bin/env bash
# Fluxo da execucao do contrato de ponta a ponta, com o relayer em container e o
# oraculo emissor no ar:
#   AuthN/Z (carteiras, CriarVeiculo, provas, SolicitarTransferencia) ->
#   pagamento na XRPLEVM pela carteira do comprador e registrado (pacote
#   SolicitaEmissaoCRLV pelo channel da emissao) ->
#   relayer entrega -> oraculo revoga a CRLV anterior, emite a nova e grava o
#   ack -> relayer traz o ack (AckRecebido) -> ConcluirTransferencia (novo dono
#   e nova CRLV no cc_veiculo, pedido CONCLUIDO)
# Depois: a CRLV antiga nao prova mais, a nova prova; a prova antiga do antigo
# dono reapresentada e barrada pelo cc_veiculo (PROPRIETARIO_DIVERGENTE) e o
# novo dono abre outra transferencia como vendedor.
# Auditoria: validades das credenciais e ids das CNHs fora das duas chains; DIDs,
# placa e ids das CRLVs aparecem nos pacotes por desenho.
# Uso: ./fluxo_execucao.sh   (make channel-emissao, up-xrplevm, channel-pagamento,
#      configurar-processo, up-servico, up-oraculo, up-relayer e up-relayer-pagamento)

set -euo pipefail

TEST_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$TEST_DIR/../../utils.sh"

SERVICO="${SERVICO:-http://127.0.0.1:8080}"
INDY_RPC="${INDY_RPC:-http://127.0.0.1:8645}"
LOG="${LOG:-${TMPDIR:-/tmp}/fluxo_execucao.log}"
CARTEIRAS_DIR="$TEST_DIR/../../../../credenciais/dados/carteiras"
ORACULO_PID="${ORACULO_PID:-$TEST_DIR/../../../../credenciais/dados/oraculo.pid}"
PRAZO_ACK_SEG="${PRAZO_ACK_SEG:-180}"

# dados do teste: as validades sao o "dado pessoal" procurado nas chains
SUFIXO="$(date +%H%M%S)"
PLACA="${PLACA:-T36${SUFIXO}}"
VENDEDOR="fe-vendedor-$SUFIXO"
COMPRADOR="fe-comprador-$SUFIXO"
VAL_CNH_VENDEDOR="20310719"
VAL_CNH_COMPRADOR="20300527"
VAL_CRLV="20271129"

source "$TEST_DIR/fabric_utils.sh"

AUDITORIA="$(mktemp -d)"
trap 'rm -rf "$AUDITORIA"' EXIT

# Uso: chama <metodo> <caminho> [json]
chama() {
	curl -s -X "$1" "$SERVICO$2" -H 'Content-Type: application/json' ${3:+-d "$3"}
}

# pedido de prova do servico para o papel
pedido_prova() {
	chama POST /pedidos "$(jq -cn --arg p "$1" --arg placa "$PLACA" '{papel: $p, placa: $placa}')"
}

# prova da carteira no papel, como vai para o chaincode: {pedido, prova, assinatura};
# sem prova possivel, imprime o erro do servico
prova() {
	local p r
	p="$(pedido_prova "$2")"
	r="$(chama POST /provar "$(jq -cn --arg c "$1" --argjson p "$(jq -c .pedido <<<"$p")" '{carteira: $c, pedido: $p}')")"
	if [[ -z "$(jq -r '.prova // empty' <<<"$r")" ]]; then
		echo "$r"
		return
	fi
	jq -cn --arg id "$(jq -r .id <<<"$p")" --argjson r "$r" '{pedido: $id, prova: $r.prova, assinatura: $r.assinatura}'
}

# veredito do servico para uma prova {pedido, prova, assinatura}
veredito() {
	if [[ -z "$(jq -r '.prova // empty' <<<"$1")" ]]; then
		echo '{"valida":false}'
		return
	fi
	chama POST /verificar "$1"
}

veiculo() {
	cc_query cc_veiculo "{\"function\":\"GetVeiculo\",\"Args\":[\"$1\"]}"
}

pedido() {
	cc_query cc_transferencia "{\"function\":\"ConsultarPedido\",\"Args\":[\"$1\"]}"
}

pedido_da_placa_em() {
	cc_query cc_transferencia '{"function":"ListarPedidos","Args":[]}' |
		jq -r --arg p "$1" --arg e "$2" '[.[] | select(.placa == $p and .estado == $e)][0].id // empty'
}

# Uso: solicitar <prova do vendedor> <prova do comprador>
solicitar() {
	cc_invoke cc_transferencia "$(jq -cn --arg p "$PLACA" --arg pv "$1" --arg pc "$2" \
		'{function: "SolicitarTransferencia", Args: [$p, "ANONCREDS", $pv, $pc, "50000000000"]}')"
}

# espera o ack do pacote de emissao (relayer + oraculo) e imprime o QueryAck
esperar_ack() {
	local fim=$((SECONDS + PRAZO_ACK_SEG)) res
	while true; do
		res="$(cc_query cc_ibc "{\"function\":\"QueryAck\",\"Args\":[\"$PORTA\",\"$CANAL\",\"$1\"]}")"
		if [[ "$(jq -r .estado <<<"$res")" != "PENDENTE" ]] || ((SECONDS >= fim)); then
			echo "$res"
			return
		fi
		sleep 3
	done
}

: >"$LOG"
infoln "Fluxo da execucao (placa $PLACA, log em $LOG)"

confere "servico no ar" "$(chama GET /saude | jq -r .ok)" "true"
confere "oraculo no ar" "$([[ -f "$ORACULO_PID" ]] && kill -0 "$(cat "$ORACULO_PID")" 2>/dev/null && echo sim || echo nao)" "sim"
confere "relayer em container" "$(relayer_em_container && echo sim || echo nao)" "sim"
CONFIG="$(cc_query cc_transferencia '{"function":"ConsultarConfig","Args":[]}')"
PORTA="$(jq -r .portaEmissao <<<"$CONFIG")"
CANAL="$(jq -r .canalEmissao <<<"$CONFIG")"
confere "channel da emissao configurado" "$([[ -n "$CANAL" ]] && echo sim || echo nao)" "sim"
if ((FALHAS > 0)); then
	fim_do_teste ""
fi
FABRIC_INICIO="$(altura_fabric)"
INDY_INICIO="$(cast block-number --rpc-url "$INDY_RPC")"

infoln "AuthN/Z: carteiras, emissao, CriarVeiculo e SolicitarTransferencia"
DID_VENDEDOR="$(chama POST /carteiras "{\"nome\":\"$VENDEDOR\"}" | jq -r .did)"
DID_COMPRADOR="$(chama POST /carteiras "{\"nome\":\"$COMPRADOR\"}" | jq -r .did)"
CNH_V="$(chama POST /emitir "$(jq -cn --arg c "$VENDEDOR" --arg v "$VAL_CNH_VENDEDOR" '{tipo: "CNH", carteira: $c, valores: {categoria: "B", validade: $v}}')" | jq -r .id)"
CRLV="$(chama POST /emitir "$(jq -cn --arg c "$VENDEDOR" --arg p "$PLACA" --arg v "$VAL_CRLV" '{tipo: "CRLV", carteira: $c, valores: {placa: $p, validade: $v}}')" | jq -r .id)"
CNH_C="$(chama POST /emitir "$(jq -cn --arg c "$COMPRADOR" --arg v "$VAL_CNH_COMPRADOR" '{tipo: "CNH", carteira: $c, valores: {categoria: "AB", validade: $v}}')" | jq -r .id)"
detail "vendedor $DID_VENDEDOR ($CNH_V, $CRLV), comprador $DID_COMPRADOR ($CNH_C)"
cc_invoke cc_veiculo "$(jq -cn --arg p "$PLACA" --arg d "$DID_VENDEDOR" --arg c "$CRLV" \
	'{function: "CriarVeiculo", Args: [$p, "Gol", "2020", "Prata", $d, $c]}')"

P_VENDEDOR="$(prova "$VENDEDOR" vendedor)"
solicitar "$P_VENDEDOR" "$(prova "$COMPRADOR" comprador)"
PEDIDO="$(pedido_da_placa_em "$PLACA" AGUARDANDO_PAGAMENTO)"
detail "pedido $PEDIDO"
confere "CRLV anterior no pedido" "$(pedido "$PEDIDO" | jq -r .crlvAnterior)" "$CRLV"

infoln "Pagamento na XRPLEVM: pacote SolicitaEmissaoCRLV ao DetranEmissor"
pagar_pedido "$PEDIDO" "$COMPRADOR"
PEDIDO_JSON="$(pedido "$PEDIDO")"
SEQ="$(jq -r .seqEmissao <<<"$PEDIDO_JSON")"
confere "estado" "$(jq -r .estado <<<"$PEDIDO_JSON")" "AGUARDANDO_CRLV"
confere "pedido pela sequencia (como o backend acha)" \
	"$(cc_query cc_transferencia "{\"function\":\"PedidoPorSequencia\",\"Args\":[\"$CANAL\",\"$SEQ\"]}")" "$PEDIDO"

infoln "Relayer e oraculo: emissao da nova CRLV e ack (ate ${PRAZO_ACK_SEG}s)"
RES="$(esperar_ack "$SEQ")"
confere "estado do pacote $SEQ" "$(jq -r .estado <<<"$RES")" "ACK"
ACK="$(jq -r '.ack // empty' <<<"$RES" | base64 -d)"
detail "ack: $ACK"
CRLV_NOVA="$(jq -r .idCRLV <<<"$ACK")"
confere "ack ok" "$(jq -r .ok <<<"$ACK")" "true"
confere_evento "AckRecebido {\"porta\":\"$PORTA\",\"canal\":\"$CANAL\",\"sequencia\":$SEQ}"

infoln "ConcluirTransferencia"
# com o front no ar, o backend escuta o AckRecebido e pode concluir antes
if [[ "$(pedido "$PEDIDO" | jq -r .estado)" == "AGUARDANDO_CRLV" ]]; then
	cc_invoke cc_transferencia "{\"function\":\"ConcluirTransferencia\",\"Args\":[\"$PEDIDO\"]}"
else
	detail "concluido pelo backend do front"
fi
PEDIDO_JSON="$(pedido "$PEDIDO")"
confere "estado" "$(jq -r .estado <<<"$PEDIDO_JSON")" "CONCLUIDO"
confere "nova CRLV no pedido" "$(jq -r .crlvNova <<<"$PEDIDO_JSON")" "$CRLV_NOVA"
confere "veiculo (dono, CRLV, situacao, pedido)" \
	"$(veiculo "$PLACA" | jq -r '"\(.didProprietario) \(.vcCRLVID) \(.situacao) [\(.pedidoAbertoID)]"')" \
	"$DID_COMPRADOR $CRLV_NOVA Regular []"
confere "CRLVs no servico" \
	"$(chama GET /emitidas | jq -c --arg a "$CRLV" --arg b "$CRLV_NOVA" '[.[] | select(.id == $a or .id == $b) | {id, carteira, revogada}]')" \
	"[{\"id\":\"$CRLV\",\"carteira\":\"$VENDEDOR\",\"revogada\":true},{\"id\":\"$CRLV_NOVA\",\"carteira\":\"$COMPRADOR\",\"revogada\":false}]"

infoln "Depois da transferencia"
confere "prova do antigo dono com a CRLV antiga" "$(veredito "$(prova "$VENDEDOR" vendedor)" | jq -r '.valida // false')" "false"
confere "prova do novo dono com a CRLV nova" "$(veredito "$(prova "$COMPRADOR" vendedor)" | jq -r '.valida // false')" "true"
# a prova de antes da venda ainda tem veredito guardado no servico: quem barra e o cc_veiculo
if solicitar "$P_VENDEDOR" "$(prova "$COMPRADOR" comprador)"; then
	errorln "a prova antiga do antigo dono deveria ser barrada"
	FALHAS=$((FALHAS + 1))
else
	confere "prova antiga do antigo dono" "$(grep -o 'PROPRIETARIO_DIVERGENTE' "$LOG" | tail -1)" "PROPRIETARIO_DIVERGENTE"
fi
solicitar "$(prova "$COMPRADOR" vendedor)" "$(prova "$VENDEDOR" comprador)"
PEDIDO2="$(pedido_da_placa_em "$PLACA" AGUARDANDO_PAGAMENTO)"
confere "novo dono vende (pedido $PEDIDO2)" "$(pedido "$PEDIDO2" | jq -r '"\(.didOrigem) \(.crlvAnterior)"')" "$DID_COMPRADOR $CRLV_NOVA"
confere "situacao" "$(veiculo "$PLACA" | jq -r .situacao)" "Em Transferência"

infoln "Auditoria de privacidade (blocos gerados durante o teste)"
FABRIC_FIM="$(altura_fabric)"
INDY_FIM="$(cast block-number --rpc-url "$INDY_RPC")"
mkdir -p "$AUDITORIA/fabric"
blocos_fabric "$FABRIC_INICIO" "$FABRIC_FIM" "$AUDITORIA/fabric"
dump_indy "$INDY_INICIO" "$INDY_FIM" "$AUDITORIA/indy.txt"
detail "Fabric: blocos $FABRIC_INICIO a $((FABRIC_FIM - 1)); indy_besu: blocos $INDY_INICIO a $INDY_FIM ($(wc -l <"$AUDITORIA/indy.txt") itens)"
# por desenho: DIDs das partes, placa e ids das CRLVs vao no pacote de emissao
audita "DID do comprador" "$DID_COMPRADOR" sim sim
audita "placa" "$PLACA" sim sim
audita "id da CRLV anterior" "$CRLV" sim sim
for v in "$VAL_CNH_VENDEDOR" "$VAL_CNH_COMPRADOR" "$VAL_CRLV"; do
	audita "validade $v" "$v" nao nao
done
audita "id $CNH_V" "$CNH_V" nao nao
audita "id $CNH_C" "$CNH_C" nao nao

rm -f "$CARTEIRAS_DIR/$VENDEDOR.json" "$CARTEIRAS_DIR/$COMPRADOR.json"
fim_do_teste "Fluxo da execucao confere, sem dados pessoais nas chains."
