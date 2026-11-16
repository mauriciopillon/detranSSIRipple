#!/usr/bin/env bash
# Garantias da execucao simplificada pelo front: o pagamento ja foi feito, entao
# a nova CRLV tem de sair e a transferencia concluir mesmo com uma parte fora do
# ar. Cada cenario faz a AuthN/Z pelo front e paga (SimularPagamento):
#   1. oraculo fora do ar no pagamento -> pedido parado em AGUARDANDO_CRLV, sem
#      ack; o oraculo volta, emite, e o backend conclui pelo AckRecebido
#   2. front fora do ar quando o ack chega -> o pedido espera em AGUARDANDO_CRLV
#      com o ack ja no cc_ibc; o front volta e o backend conclui os pendentes
#   3. pacote da emissao expirado (relayer parado, timeout curto) -> o backend
#      reenvia pelo PacoteTimeout e conclui pelo ack do novo pacote
# Em todos: novo dono e nova CRLV no cc_veiculo, uma nova CRLV so, na carteira
# do comprador, e a anterior revogada.
# Auditoria (como na execucao): validades e ids das CNHs fora das duas chains.
# Uso: ./fluxo_garantias.sh   (make channel-emissao, configurar-processo,
#      up-servico, up-oraculo, up-relayer e up-front)

set -euo pipefail

TEST_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$TEST_DIR/../../utils.sh"

PROJETO="$(cd "$TEST_DIR/../../../.." && pwd)"
FRONT="${FRONT:-http://127.0.0.1:50000}"
INDY_RPC="${INDY_RPC:-http://127.0.0.1:8645}"
LOG="${LOG:-${TMPDIR:-/tmp}/fluxo_garantias.log}"
CARTEIRAS_DIR="$PROJETO/credenciais/dados/carteiras"
ORACULO_PID="$PROJETO/credenciais/dados/oraculo.pid"
CONFIGURAR="$PROJETO/fabric/identidades/configurar_processo.sh"
DEPLOYMENTS="$PROJETO/indy-besu/deployments/indy_besu.json"
FRONT_CONTAINER="${FRONT_CONTAINER:-detran_front}"
RELAYER_CONTAINER="${RELAYER_CONTAINER:-relayer_fabric_indy}"
TIMEOUT_CURTO="${TIMEOUT_CURTO:-20}"
PRAZO_SEG="${PRAZO_SEG:-180}"
SUFIXO="$(date +%H%M%S)"

source "$TEST_DIR/fabric_utils.sh"

AUDITORIA="$(mktemp -d)"
CARTEIRAS=()
# falhe onde falhar: tudo de volta no ar, timeout longo na config
restaurar() {
	docker start "$RELAYER_CONTAINER" "$FRONT_CONTAINER" >/dev/null 2>&1 || true
	make -s -C "$PROJETO" up-oraculo >/dev/null 2>&1 || true
	"$CONFIGURAR" >>"$LOG" 2>&1 || true
	for c in "${CARTEIRAS[@]}"; do
		rm -f "$CARTEIRAS_DIR/$c.json"
	done
	rm -rf "$AUDITORIA"
}
trap restaurar EXIT

# Uso: api <metodo> <caminho> [json]; imprime o corpo
api() {
	curl -s -X "$1" "$FRONT/api$2" -H 'Content-Type: application/json' ${3:+-d "$3"}
}

pedido() {
	api GET "/transferencias/pedidos/$1" | jq -c .pedido
}

estado() {
	pedido "$1" | jq -r .estado
}

# Uso: esperar <segundos> <comando...>: repete ate o comando dar certo
esperar() {
	local fim=$((SECONDS + $1))
	shift
	until "$@"; do
		((SECONDS >= fim)) && return 1
		sleep 3
	done
}

concluido() {
	[[ "$(estado "$1")" == "CONCLUIDO" ]]
}

front_no_ar() {
	[[ "$(api GET /transferencias/escuta 2>/dev/null | jq -r .conectada 2>/dev/null)" == "true" ]]
}

pacote_com_ack() {
	[[ "$(cc_query cc_ibc "{\"function\":\"QueryAck\",\"Args\":[\"$PORTA\",\"$CANAL\",\"$1\"]}" | jq -r .estado)" == "ACK" ]]
}

pacote_expirado() {
	[[ "$(cc_query cc_ibc "{\"function\":\"QueryAck\",\"Args\":[\"$PORTA\",\"$CANAL\",\"$1\"]}" | jq -r .estado)" == "TIMEOUT" ]]
}

situacao_emissor() {
	cast call --rpc-url "$INDY_RPC" "$EMISSOR" "situacao(string)(uint8)" "$1"
}

# o pacote ja chegou ao DetranEmissor
no_emissor() {
	[[ "$(situacao_emissor "$1")" != "0" ]]
}

# validades e ids das CNHs de cada cenario: o "dado pessoal" procurado nas chains
VALIDADES=()
CNHS=()

# AuthN/Z pelo front ate AGUARDANDO_PAGAMENTO; define PEDIDO, PLACA, CRLV,
# COMPRADOR e DID_COMPRADOR
# Uso: transferencia <cenario> <mes das validades>
transferencia() {
	local v="ga$1-vendedor-$SUFIXO" c="ga$1-comprador-$SUFIXO" did_v cnh_v cnh_c
	local val_v="2031-$2-11" val_c="2030-$2-12" val_crlv="2027-$2-13"
	PLACA="T44$1${SUFIXO:2}"
	COMPRADOR="$c"
	CARTEIRAS+=("$v" "$c")
	VALIDADES+=("${val_v//-/}" "${val_c//-/}" "${val_crlv//-/}")
	did_v="$(api POST /identidades/carteiras "{\"nome\":\"$v\"}" | jq -r .did)"
	DID_COMPRADOR="$(api POST /identidades/carteiras "{\"nome\":\"$c\"}" | jq -r .did)"
	cnh_v="$(api POST /identidades/emitir "$(jq -cn --arg c "$v" --arg d "$val_v" '{tipo: "CNH", carteira: $c, categoria: "B", validade: $d}')" | jq -r .id)"
	CRLV="$(api POST /identidades/emitir "$(jq -cn --arg c "$v" --arg p "$PLACA" --arg d "$val_crlv" '{tipo: "CRLV", carteira: $c, placa: $p, validade: $d}')" | jq -r .id)"
	cnh_c="$(api POST /identidades/emitir "$(jq -cn --arg c "$c" --arg d "$val_c" '{tipo: "CNH", carteira: $c, categoria: "AB", validade: $d}')" | jq -r .id)"
	CNHS+=("$cnh_v" "$cnh_c")
	api POST /veiculos "$(jq -cn --arg p "$PLACA" --arg d "$did_v" --arg crlv "$CRLV" \
		'{placa: $p, modelo: "Gol", anoFabricacao: "2020", cor: "Prata", didProprietario: $d, vcCRLVID: $crlv}')" >>"$LOG"
	PEDIDO="$(api POST /transferencias/pedidos "$(jq -cn --arg p "$PLACA" --arg v "$v" --arg c "$c" \
		'{placa: $p, carteiraVendedor: $v, carteiraComprador: $c, valorVeiculo: "50000000000", contaXRPLVendedor: "rVendedor", contaXRPLComprador: "rComprador"}')" |
		jq -r .pedidoID)"
	detail "pedido $PEDIDO (placa $PLACA, $CRLV do vendedor $did_v)"
	confere "estado" "$(estado "$PEDIDO")" "AGUARDANDO_PAGAMENTO"
}

# o que vale para todo cenario concluido
confere_conclusao() {
	local p nova emitidas
	p="$(pedido "$PEDIDO")"
	nova="$(jq -r .crlvNova <<<"$p")"
	confere "estado" "$(jq -r .estado <<<"$p")" "CONCLUIDO"
	confere "veiculo (dono, CRLV, situacao)" "$(api GET "/veiculos/$PLACA" | jq -r '"\(.didProprietario) \(.vcCRLVID) \(.situacao)"')" \
		"$DID_COMPRADOR $nova Regular"
	emitidas="$(api GET /identidades/emitidas)"
	confere "uma nova CRLV, na carteira do comprador" \
		"$(jq -c --arg c "$COMPRADOR" '[.[] | select(.tipo == "CRLV" and .carteira == $c) | {id, revogada}]' <<<"$emitidas")" \
		"[{\"id\":\"$nova\",\"revogada\":false}]"
	confere "CRLV anterior revogada" "$(jq -r --arg id "$CRLV" '.[] | select(.id == $id) | .revogada' <<<"$emitidas")" "true"
}

: >"$LOG"
infoln "Garantias da execucao simplificada pelo front (log em $LOG)"
confere "front e escuta no ar" "$(front_no_ar && echo sim || echo nao)" "sim"
confere "oraculo no ar" "$([[ -f "$ORACULO_PID" ]] && kill -0 "$(cat "$ORACULO_PID")" 2>/dev/null && echo sim || echo nao)" "sim"
confere "relayer em container" "$(relayer_em_container && echo sim || echo nao)" "sim"
CONFIG="$(cc_query cc_transferencia '{"function":"ConsultarConfig","Args":[]}')"
PORTA="$(jq -r .portaEmissao <<<"$CONFIG")"
CANAL="$(jq -r .canalEmissao <<<"$CONFIG")"
confere "channel da emissao configurado" "$([[ -n "$CANAL" ]] && echo sim || echo nao)" "sim"
EMISSOR="$(jq -r .detran_emissor "$DEPLOYMENTS")"
if ((FALHAS > 0)); then
	fim_do_teste ""
fi
FABRIC_INICIO="$(altura_fabric)"
INDY_INICIO="$(cast block-number --rpc-url "$INDY_RPC")"

infoln "Cenario 1: oraculo fora do ar no pagamento"
transferencia 1 04
make -s -C "$PROJETO" down-oraculo
api POST "/transferencias/pedidos/$PEDIDO/simular-pagamento" >>"$LOG"
SEQ="$(pedido "$PEDIDO" | jq -r .seqEmissao)"
esperar 60 no_emissor "$PEDIDO" || true
# tempo de sobra para um oraculo no ar ter emitido
sleep 10
confere "sem oraculo: DetranEmissor (1 = PENDENTE)" "$(situacao_emissor "$PEDIDO")" "1"
confere "sem oraculo: pedido parado" "$(estado "$PEDIDO")" "AGUARDANDO_CRLV"
confere "sem oraculo: pacote $SEQ sem ack" "$(pacote_com_ack "$SEQ" && echo ack || echo pendente)" "pendente"
make -s -C "$PROJETO" up-oraculo >/dev/null 2>&1
esperar "$PRAZO_SEG" concluido "$PEDIDO" || true
confere_conclusao
confere "concluido pelo backend (AckRecebido)" "$(api GET /transferencias/escuta | jq -r '"\(.ultimo.pedidoID) \(.ultimo.origem | split(" ")[0])"')" \
	"$PEDIDO AckRecebido"

infoln "Cenario 2: front fora do ar quando o ack chega"
transferencia 2 05
docker stop "$FRONT_CONTAINER" >/dev/null
cc_invoke cc_transferencia "{\"function\":\"SimularPagamento\",\"Args\":[\"$PEDIDO\"]}"
SEQ="$(cc_query cc_transferencia "{\"function\":\"ConsultarPedido\",\"Args\":[\"$PEDIDO\"]}" | jq -r .seqEmissao)"
esperar "$PRAZO_SEG" pacote_com_ack "$SEQ" || true
confere "sem front: ack do pacote $SEQ no cc_ibc" "$(pacote_com_ack "$SEQ" && echo ack || echo pendente)" "ack"
confere "sem front: pedido parado" \
	"$(cc_query cc_transferencia "{\"function\":\"ConsultarPedido\",\"Args\":[\"$PEDIDO\"]}" | jq -r .estado)" "AGUARDANDO_CRLV"
docker start "$FRONT_CONTAINER" >/dev/null
esperar 60 front_no_ar || true
esperar "$PRAZO_SEG" concluido "$PEDIDO" || true
confere_conclusao
confere "concluido pelo backend ao voltar (pendente)" "$(api GET /transferencias/escuta | jq -r '"\(.ultimo.pedidoID) \(.ultimo.origem)"')" \
	"$PEDIDO pendente"

infoln "Cenario 3: pacote da emissao expirado (relayer parado, timeout de ${TIMEOUT_CURTO}s)"
transferencia 3 06
docker stop "$RELAYER_CONTAINER" >/dev/null
TIMEOUT_PACOTE_SEG="$TIMEOUT_CURTO" "$CONFIGURAR" >>"$LOG" 2>&1
api POST "/transferencias/pedidos/$PEDIDO/simular-pagamento" >>"$LOG"
ENVIO=$SECONDS
SEQ1="$(pedido "$PEDIDO" | jq -r .seqEmissao)"
# o reenvio do backend usa o timeout longo
"$CONFIGURAR" >>"$LOG" 2>&1
sleep $((TIMEOUT_CURTO + 5 - (SECONDS - ENVIO) > 0 ? TIMEOUT_CURTO + 5 - (SECONDS - ENVIO) : 0))
docker start "$RELAYER_CONTAINER" >/dev/null
esperar "$PRAZO_SEG" pacote_expirado "$SEQ1" || true
confere "pacote $SEQ1 expirado" "$(pacote_expirado "$SEQ1" && echo sim || echo nao)" "sim"
esperar "$PRAZO_SEG" concluido "$PEDIDO" || true
confere_conclusao
confere "reenviado pelo backend (PacoteTimeout)" "$(api GET /transferencias/escuta | jq -r '"\(.reenvio.pedidoID) \(.reenvio.origem | split(" ")[0])"')" \
	"$PEDIDO PacoteTimeout"
confere "concluido por outro pacote" "$([[ "$(pedido "$PEDIDO" | jq -r .seqEmissao)" != "$SEQ1" ]] && echo sim || echo nao)" "sim"

infoln "Auditoria de privacidade (blocos gerados durante o teste)"
FABRIC_FIM="$(altura_fabric)"
INDY_FIM="$(cast block-number --rpc-url "$INDY_RPC")"
mkdir -p "$AUDITORIA/fabric"
blocos_fabric "$FABRIC_INICIO" "$FABRIC_FIM" "$AUDITORIA/fabric"
dump_indy "$INDY_INICIO" "$INDY_FIM" "$AUDITORIA/indy.txt"
detail "Fabric: blocos $FABRIC_INICIO a $((FABRIC_FIM - 1)); indy_besu: blocos $INDY_INICIO a $INDY_FIM"
audita "DID do comprador (controle)" "$DID_COMPRADOR" sim sim
for v in "${VALIDADES[@]}"; do
	audita "validade $v" "$v" nao nao
done
for c in "${CNHS[@]}"; do
	audita "id $c" "$c" nao nao
done

fim_do_teste "Com oraculo, front ou pacote fora do caminho, a CRLV saiu e as transferencias concluiram, sem dados pessoais nas chains."
