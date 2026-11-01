#!/usr/bin/env bash
# Fluxo feliz da AuthN/Z com AnonCreds:
#   config da subida -> carteiras e emissao pelo servico -> CriarVeiculo -> provas
#   verificadas pelo servico -> SolicitarTransferencia (pedido ja em
#   AGUARDANDO_PAGAMENTO, veiculo reservado) -> segunda reserva recusada
# Uso: ./fluxo_feliz.sh   (make configurar-processo e make up-servico)

set -euo pipefail

TEST_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$TEST_DIR/../../utils.sh"

SERVICO="${SERVICO:-http://127.0.0.1:8080}"
LOG="${LOG:-${TMPDIR:-/tmp}/fluxo_feliz.log}"
CARTEIRAS_DIR="$TEST_DIR/../../../../credenciais/dados/carteiras"

# dados do teste
SUFIXO="$(date +%H%M%S)"
PLACA="${PLACA:-T24${SUFIXO}}"
VENDEDOR="ff-vendedor-$SUFIXO"
COMPRADOR="ff-comprador-$SUFIXO"

source "$TEST_DIR/fabric_utils.sh"

# Uso: chama <metodo> <caminho> [json]
chama() {
	curl -s -X "$1" "$SERVICO$2" -H 'Content-Type: application/json' ${3:+-d "$3"}
}

# veredito do servico para a carteira no papel (prova, assinatura e verificacao)
veredito() {
	local p r
	p="$(chama POST /pedidos "$(jq -cn --arg p "$2" --arg placa "$PLACA" '{papel: $p, placa: $placa}')")"
	r="$(chama POST /provar "$(jq -cn --arg c "$1" --argjson p "$(jq -c .pedido <<<"$p")" '{carteira: $c, pedido: $p}')")"
	chama POST /verificar "$(jq -cn --arg id "$(jq -r .id <<<"$p")" --argjson prova "$(jq -c .prova <<<"$r")" \
		--arg a "$(jq -r .assinatura <<<"$r")" '{pedido: $id, prova: $prova, assinatura: $a}')"
}

veiculo() {
	cc_query cc_veiculo "{\"function\":\"GetVeiculo\",\"Args\":[\"$1\"]}" | jq -r .situacao
}

# Uso: solicitar <placa> <credDefs json>
solicitar() {
	cc_invoke cc_transferencia "$(jq -cn --arg p "$1" --arg dv "$DID_VENDEDOR" --arg dc "$DID_COMPRADOR" --arg cd "$2" \
		'{function: "SolicitarTransferencia", Args: [$p, $dv, $dc, "ANONCREDS", $cd, "50000000000", "rVendedor", "rComprador"]}')"
}

# id do pedido aberto para a placa
pedido_da_placa() {
	cc_query cc_transferencia '{"function":"ListarPedidos","Args":[]}' | jq -r --arg p "$1" '[.[] | select(.placa == $p)][0].id // empty'
}

pedido() {
	cc_query cc_transferencia "{\"function\":\"ConsultarPedido\",\"Args\":[\"$1\"]}"
}

: >"$LOG"
infoln "Fluxo feliz da AuthN/Z (placa $PLACA, log em $LOG)"

confere "servico no ar" "$(chama GET /saude | jq -r .ok)" "true"
DID_DETRAN="$(chama GET /artefatos | jq -r .did)"

infoln "Config feita na subida (make configurar-processo)"
CONFIG="$(cc_query cc_transferencia '{"function":"ConsultarConfig","Args":[]}')"
confere "didDetran" "$(jq -r .didDetran <<<"$CONFIG")" "$DID_DETRAN"

infoln "Carteiras e emissao pelo servico"
DID_VENDEDOR="$(chama POST /carteiras "{\"nome\":\"$VENDEDOR\"}" | jq -r .did)"
DID_COMPRADOR="$(chama POST /carteiras "{\"nome\":\"$COMPRADOR\"}" | jq -r .did)"
chama POST /emitir "$(jq -cn --arg c "$VENDEDOR" '{tipo: "CNH", carteira: $c, valores: {categoria: "B", validade: "20310101"}}')" >/dev/null
CRLV="$(chama POST /emitir "$(jq -cn --arg c "$VENDEDOR" --arg p "$PLACA" '{tipo: "CRLV", carteira: $c, valores: {placa: $p, validade: "20271231"}}')" | jq -r .id)"
chama POST /emitir "$(jq -cn --arg c "$COMPRADOR" '{tipo: "CNH", carteira: $c, valores: {categoria: "AB", validade: "20300615"}}')" >/dev/null
detail "vendedor $DID_VENDEDOR (CNH e $CRLV), comprador $DID_COMPRADOR (CNH)"

infoln "CriarVeiculo (cc_veiculo)"
cc_invoke cc_veiculo "$(jq -cn --arg p "$PLACA" --arg d "$DID_VENDEDOR" --arg c "$CRLV" \
	'{function: "CriarVeiculo", Args: [$p, "Gol", "2020", "Prata", $d, $c]}')"
confere "situacao" "$(veiculo "$PLACA")" "Regular"

infoln "Provas AnonCreds verificadas pelo servico"
V_VENDEDOR="$(veredito "$VENDEDOR" vendedor)"
V_COMPRADOR="$(veredito "$COMPRADOR" comprador)"
confere "veredito do vendedor" "$(jq -r .valida <<<"$V_VENDEDOR")" "true"
confere "veredito do comprador" "$(jq -r .valida <<<"$V_COMPRADOR")" "true"
confere "titular do vendedor" "$(jq -r .titular <<<"$V_VENDEDOR")" "$DID_VENDEDOR"
# CredDefs das duas provas, sem repetir (a CNH aparece nas duas)
CRED_DEFS="$(jq -cs '[.[].credDefs[] | {id, hash}] | unique_by(.id)' <<<"$V_VENDEDOR$V_COMPRADOR")"
detail "CredDefs: $CRED_DEFS"

infoln "SolicitarTransferencia (cc_transferencia -> cc_veiculo por C2C)"
solicitar "$PLACA" "$CRED_DEFS"
PEDIDO="$(pedido_da_placa "$PLACA")"
detail "pedido $PEDIDO"
PEDIDO_JSON="$(pedido "$PEDIDO")"
confere "estado do pedido" "$(jq -r .estado <<<"$PEDIDO_JSON")" "AGUARDANDO_PAGAMENTO"
confere "formato" "$(jq -r .formato <<<"$PEDIDO_JSON")" "ANONCREDS"
confere "CredDefs gravadas" "$(jq -c .credDefs <<<"$PEDIDO_JSON")" "$CRED_DEFS"
detail "prazo de pagamento: $(jq -r .prazoPagamento <<<"$PEDIDO_JSON")"
confere "situacao" "$(veiculo "$PLACA")" "Em Transferência"

infoln "Segunda reserva da mesma placa"
if solicitar "$PLACA" "$CRED_DEFS"; then
	errorln "a segunda SolicitarTransferencia deveria ser recusada"
	FALHAS=$((FALHAS + 1))
else
	confere "recusa" "$(grep -o 'VEICULO_RESERVADO' "$LOG" | tail -1)" "VEICULO_RESERVADO"
fi

rm -f "$CARTEIRAS_DIR/$VENDEDOR.json" "$CARTEIRAS_DIR/$COMPRADOR.json"
fim_do_teste "Fluxo feliz confere."
