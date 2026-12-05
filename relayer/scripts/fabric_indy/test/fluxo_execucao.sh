#!/usr/bin/env bash
# Fluxo da execucao do contrato de ponta a ponta, com o relayer em container e o
# oraculo emissor no ar:
#   AuthN/Z (carteiras, CriarVeiculo, provas, atestados, SolicitarTransferencia) ->
#   pagamento na XRPLEVM pela carteira do comprador e registrado (pacote
#   SolicitaEmissaoCRLV pelo channel da emissao) ->
#   relayer entrega -> oraculo revoga a CRLV anterior, emite a nova e grava o
#   ack -> relayer traz o ack (AckRecebido) -> ConcluirTransferencia (novo dono
#   e nova CRLV no cc_veiculo, pedido CONCLUIDO)
# Depois: a CRLV antiga nao prova mais, a nova prova; o atestado antigo do
# antigo dono reapresentado e barrado pelo cc_transferencia (PROVA_REUTILIZADA)
# e o novo dono abre outra transferencia como vendedor.
# Auditoria: validades das credenciais e ids das CNHs fora das tres chains; DIDs,
# placa e ids das CRLVs aparecem nos pacotes da emissao por desenho, mas nao na
# XRPLEVM, que so ve a VP do pagamento (id do pagamento e transacao assinada, com
# a conta do vendedor).
# Uso: ./fluxo_execucao.sh   (make channel-emissao, up-xrplevm, channel-pagamento,
#      configurar-processo, up-servico, up-oraculo, up-relayer e up-relayer-pagamento)

set -euo pipefail

TEST_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$TEST_DIR/../../utils.sh"

SERVICO="${SERVICO:-http://127.0.0.1:8080}"
INDY_RPC="${INDY_RPC:-http://127.0.0.1:8645}"
LOG="${LOG:-${TMPDIR:-/tmp}/fluxo_execucao.log}"
CARTEIRAS_DIR="$TEST_DIR/../../../../credenciais/dados/carteiras"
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

# prova da carteira no papel, como vai ao servico: {pedido, prova, assinatura};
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

# atestado do servico para a prova (veredito assinado que vai para o chaincode)
atestado_de() {
	veredito "$1" | jq -c '.atestado // empty'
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

# Uso: solicitar <atestado do vendedor> <atestado do comprador>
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
confere "oraculo no ar" "$(oraculo_no_ar && echo sim || echo nao)" "sim"
confere "relayer em container" "$(relayer_em_container && echo sim || echo nao)" "sim"
CONFIG="$(cc_query cc_transferencia '{"function":"ConsultarConfig","Args":[]}')"
PORTA="$(jq -r .portaEmissao <<<"$CONFIG")"
CANAL="$(jq -r .canalEmissao <<<"$CONFIG")"
confere "channel da emissao configurado" "$([[ -n "$CANAL" ]] && echo sim || echo nao)" "sim"
if ((FALHAS > 0)); then
	fim_do_teste ""
fi
inicio_auditoria

infoln "AuthN/Z: carteiras, emissao, CriarVeiculo e SolicitarTransferencia"
DID_VENDEDOR="$(chama POST /carteiras "{\"nome\":\"$VENDEDOR\"}" | jq -r .did)"
DID_COMPRADOR="$(chama POST /carteiras "{\"nome\":\"$COMPRADOR\"}" | jq -r .did)"
CNH_V="$(chama POST /emitir "$(jq -cn --arg c "$VENDEDOR" --arg v "$VAL_CNH_VENDEDOR" '{tipo: "CNH", carteira: $c, valores: {categoria: "B", validade: $v}}')" | jq -r .id)"
CRLV="$(chama POST /emitir "$(jq -cn --arg c "$VENDEDOR" --arg p "$PLACA" --arg v "$VAL_CRLV" '{tipo: "CRLV", carteira: $c, valores: {placa: $p, validade: $v}}')" | jq -r .id)"
CNH_C="$(chama POST /emitir "$(jq -cn --arg c "$COMPRADOR" --arg v "$VAL_CNH_COMPRADOR" '{tipo: "CNH", carteira: $c, valores: {categoria: "AB", validade: $v}}')" | jq -r .id)"
detail "vendedor $DID_VENDEDOR ($CNH_V, $CRLV), comprador $DID_COMPRADOR ($CNH_C)"
cc_invoke cc_veiculo "$(jq -cn --arg p "$PLACA" --arg d "$DID_VENDEDOR" --arg c "$CRLV" \
	'{function: "CriarVeiculo", Args: [$p, "Gol", "2020", "Prata", $d, $c]}')"

A_VENDEDOR="$(atestado_de "$(prova "$VENDEDOR" vendedor)")"
solicitar "$A_VENDEDOR" "$(atestado_de "$(prova "$COMPRADOR" comprador)")"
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
# o atestado de antes da venda ja foi usado: o cc_transferencia recusa
if solicitar "$A_VENDEDOR" "$(atestado_de "$(prova "$COMPRADOR" comprador)")"; then
	errorln "o atestado antigo do antigo dono deveria ser barrado"
	FALHAS=$((FALHAS + 1))
else
	confere "atestado antigo do antigo dono" "$(grep -o 'PROVA_REUTILIZADA' "$LOG" | tail -1)" "PROVA_REUTILIZADA"
fi
solicitar "$(atestado_de "$(prova "$COMPRADOR" vendedor)")" "$(atestado_de "$(prova "$VENDEDOR" comprador)")"
PEDIDO2="$(pedido_da_placa_em "$PLACA" AGUARDANDO_PAGAMENTO)"
confere "novo dono vende (pedido $PEDIDO2)" "$(pedido "$PEDIDO2" | jq -r '"\(.didOrigem) \(.crlvAnterior)"')" "$DID_COMPRADOR $CRLV_NOVA"
confere "situacao" "$(veiculo "$PLACA" | jq -r .situacao)" "Em Transferência"

infoln "Auditoria de privacidade (blocos gerados durante o teste)"
coleta_auditoria
# por desenho: DIDs das partes, placa e ids das CRLVs vao no pacote de emissao
audita "DID do comprador" "$DID_COMPRADOR" sim sim nao
audita "conta do vendedor (controle)" "${DID_VENDEDOR##*:0x}" sim sim sim
audita "placa" "$PLACA" sim sim nao
audita "id da CRLV anterior" "$CRLV" sim sim nao
for v in "$VAL_CNH_VENDEDOR" "$VAL_CNH_COMPRADOR" "$VAL_CRLV"; do
	audita "validade $v" "$v" nao nao nao
done
audita "id $CNH_V" "$CNH_V" nao nao nao
audita "id $CNH_C" "$CNH_C" nao nao nao

rm -f "$CARTEIRAS_DIR/$VENDEDOR.json" "$CARTEIRAS_DIR/$COMPRADOR.json"
fim_do_teste "Fluxo da execucao confere, sem dados pessoais nas chains."
