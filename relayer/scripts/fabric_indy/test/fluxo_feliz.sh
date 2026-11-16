#!/usr/bin/env bash
# Fluxo feliz da AuthN/Z com AnonCreds:
#   config da subida -> carteiras e emissao pelo servico -> CriarVeiculo ->
#   provas das carteiras -> SolicitarTransferencia (o cc_transferencia verifica
#   as provas pelo servico; pedido ja em AGUARDANDO_PAGAMENTO, veiculo
#   reservado) -> segunda reserva recusada
# Antes do fluxo feliz, recusados pelo chaincode sem reservar o veiculo: CNH do
# comprador revogada depois da prova, DID do comprador desativado na indy_besu e
# (so na poc) comprador sem carteira no servico; a emissao da nova CRLV depois
# do pagamento exige DIDs ativos e a carteira do comprador.
# Uso: ./fluxo_feliz.sh   (make configurar-processo e make up-servico)

set -euo pipefail

TEST_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$TEST_DIR/../../utils.sh"

SERVICO="${SERVICO:-http://127.0.0.1:8080}"
INDY_RPC="${INDY_RPC:-http://127.0.0.1:8645}"
# registro de DIDs did:ethr (EthereumExtDidRegistry) da indy_besu
DID_REGISTRY="${DID_REGISTRY:-0x0000000000000000000000000000000000018888}"
LOG="${LOG:-${TMPDIR:-/tmp}/fluxo_feliz.log}"
CARTEIRAS_DIR="$TEST_DIR/../../../../credenciais/dados/carteiras"

# dados do teste
SUFIXO="$(date +%H%M%S)"
PLACA="${PLACA:-T24${SUFIXO}}"
VENDEDOR="ff-vendedor-$SUFIXO"
COMPRADOR="ff-comprador-$SUFIXO"
REVOGADO="ff-revogado-$SUFIXO"
DESATIVADO="ff-desativado-$SUFIXO"
SEM_CARTEIRA="ff-semcarteira-$SUFIXO"

source "$TEST_DIR/fabric_utils.sh"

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

veiculo() {
	cc_query cc_veiculo "{\"function\":\"GetVeiculo\",\"Args\":[\"$1\"]}" | jq -r .situacao
}

# Uso: solicitar <placa> <prova do vendedor> <prova do comprador>
solicitar() {
	cc_invoke cc_transferencia "$(jq -cn --arg p "$1" --arg pv "$2" --arg pc "$3" \
		'{function: "SolicitarTransferencia", Args: [$p, "ANONCREDS", $pv, $pc, "50000000000", "rVendedor", "rComprador"]}')"
}

# Uso: recusado <descricao> <prova do vendedor> <prova do comprador> <motivo esperado>
recusado() {
	if solicitar "$PLACA" "$2" "$3"; then
		errorln "a SolicitarTransferencia com $1 deveria ser recusada"
		FALHAS=$((FALHAS + 1))
	else
		confere "recusa pelo chaincode" "$(grep -o "$4" "$LOG" | tail -1)" "$4"
	fi
	confere "situacao" "$(veiculo "$PLACA")" "Regular"
	confere "nenhum pedido da placa" "$(pedido_da_placa "$PLACA")" ""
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
detail "servico para os chaincodes em $(jq -r .urlServico <<<"$CONFIG")"

infoln "Carteiras e emissao pelo servico"
DID_VENDEDOR="$(chama POST /carteiras "{\"nome\":\"$VENDEDOR\"}" | jq -r .did)"
DID_COMPRADOR="$(chama POST /carteiras "{\"nome\":\"$COMPRADOR\"}" | jq -r .did)"
for c in "$REVOGADO" "$DESATIVADO" "$SEM_CARTEIRA"; do
	chama POST /carteiras "{\"nome\":\"$c\"}" >/dev/null
done
chama POST /emitir "$(jq -cn --arg c "$VENDEDOR" '{tipo: "CNH", carteira: $c, valores: {categoria: "B", validade: "20310101"}}')" >/dev/null
CRLV="$(chama POST /emitir "$(jq -cn --arg c "$VENDEDOR" --arg p "$PLACA" '{tipo: "CRLV", carteira: $c, valores: {placa: $p, validade: "20271231"}}')" | jq -r .id)"
chama POST /emitir "$(jq -cn --arg c "$COMPRADOR" '{tipo: "CNH", carteira: $c, valores: {categoria: "AB", validade: "20300615"}}')" >/dev/null
CNH_REVOGADA="$(chama POST /emitir "$(jq -cn --arg c "$REVOGADO" '{tipo: "CNH", carteira: $c, valores: {categoria: "B", validade: "20290101"}}')")"
for c in "$DESATIVADO" "$SEM_CARTEIRA"; do
	chama POST /emitir "$(jq -cn --arg c "$c" '{tipo: "CNH", carteira: $c, valores: {categoria: "B", validade: "20290101"}}')" >/dev/null
done
detail "vendedor $DID_VENDEDOR (CNH e $CRLV), comprador $DID_COMPRADOR (CNH)"

infoln "CriarVeiculo (cc_veiculo)"
cc_invoke cc_veiculo "$(jq -cn --arg p "$PLACA" --arg d "$DID_VENDEDOR" --arg c "$CRLV" \
	'{function: "CriarVeiculo", Args: [$p, "Gol", "2020", "Prata", $d, $c]}')"
confere "situacao" "$(veiculo "$PLACA")" "Regular"

infoln "CNH do comprador revogada depois da prova"
P_REVOGADO="$(prova "$REVOGADO" comprador)"
chama POST /revogar "$(jq -cn --argjson i "$(jq .indice <<<"$CNH_REVOGADA")" '{tipo: "CNH", indice: $i}')" >/dev/null
# as CNHs dividem o registro de revogacao: a prova do vendedor sai depois da
# revogacao, senao ela tambem fica desatualizada
P_VENDEDOR="$(prova "$VENDEDOR" vendedor)"
recusado "a CNH revogada" "$P_VENDEDOR" "$P_REVOGADO" \
	"PROVA_RECUSADA: comprador: estado de revogacao desatualizado"

infoln "DID do comprador desativado na indy_besu depois da prova"
P_DESATIVADO="$(prova "$DESATIVADO" comprador)"
DID_DESATIVADO="$(jq -r .did "$CARTEIRAS_DIR/$DESATIVADO.json")"
# did:ethr desativado = dono trocado para o endereco zero, pelo proprio dono
cast send --rpc-url "$INDY_RPC" --legacy --gas-price 0 \
	--private-key "$(jq -r .chave "$CARTEIRAS_DIR/$DESATIVADO.json")" \
	"$DID_REGISTRY" "changeOwner(address,address)" "${DID_DESATIVADO##*:}" \
	0x0000000000000000000000000000000000000000 >>"$LOG" 2>&1
confere "DID desativado no servico" "$(chama GET "/dids/$DID_DESATIVADO" | jq -r .metadados.deactivated)" "true"
recusado "o DID do comprador desativado" "$(prova "$VENDEDOR" vendedor)" "$P_DESATIVADO" \
	"PROVA_RECUSADA: comprador: DID desativado"

infoln "Comprador sem carteira no servico (so na poc: a nova CRLV nao teria destino)"
P_SEM_CARTEIRA="$(prova "$SEM_CARTEIRA" comprador)"
rm -f "$CARTEIRAS_DIR/$SEM_CARTEIRA.json"
recusado "o comprador sem carteira" "$(prova "$VENDEDOR" vendedor)" "$P_SEM_CARTEIRA" \
	"PROVA_RECUSADA: comprador: nenhuma carteira com o DID"

infoln "SolicitarTransferencia (provas verificadas pelo cc_transferencia, reserva no cc_veiculo por C2C)"
P_VENDEDOR="$(prova "$VENDEDOR" vendedor)"
P_COMPRADOR="$(prova "$COMPRADOR" comprador)"
solicitar "$PLACA" "$P_VENDEDOR" "$P_COMPRADOR"
PEDIDO="$(pedido_da_placa "$PLACA")"
detail "pedido $PEDIDO"
PEDIDO_JSON="$(pedido "$PEDIDO")"
confere "estado do pedido" "$(jq -r .estado <<<"$PEDIDO_JSON")" "AGUARDANDO_PAGAMENTO"
confere "formato" "$(jq -r .formato <<<"$PEDIDO_JSON")" "ANONCREDS"
confere "vendedor (titular da prova)" "$(jq -r .didOrigem <<<"$PEDIDO_JSON")" "$DID_VENDEDOR"
confere "comprador (titular da prova)" "$(jq -r .didComprador <<<"$PEDIDO_JSON")" "$DID_COMPRADOR"
confere "CredDefs gravadas (CNH e CRLV)" "$(jq -r '.credDefs | length' <<<"$PEDIDO_JSON")" "2"
detail "CredDefs: $(jq -c '[.credDefs[].id]' <<<"$PEDIDO_JSON")"
detail "prazo de pagamento: $(jq -r .prazoPagamento <<<"$PEDIDO_JSON")"
confere "situacao" "$(veiculo "$PLACA")" "Em Transferência"

infoln "Segunda reserva da mesma placa (provas novas)"
if solicitar "$PLACA" "$(prova "$VENDEDOR" vendedor)" "$(prova "$COMPRADOR" comprador)"; then
	errorln "a segunda SolicitarTransferencia deveria ser recusada"
	FALHAS=$((FALHAS + 1))
else
	confere "recusa" "$(grep -o 'VEICULO_RESERVADO' "$LOG" | tail -1)" "VEICULO_RESERVADO"
fi

rm -f "$CARTEIRAS_DIR/$VENDEDOR.json" "$CARTEIRAS_DIR/$COMPRADOR.json" "$CARTEIRAS_DIR/$REVOGADO.json" \
	"$CARTEIRAS_DIR/$DESATIVADO.json"
fim_do_teste "Fluxo feliz confere."
