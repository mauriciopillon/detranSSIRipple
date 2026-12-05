#!/usr/bin/env bash
# Fluxo feliz da AuthN/Z com AnonCreds:
#   config da subida -> carteiras e emissao pelo servico -> CriarVeiculo ->
#   provas das carteiras -> verificacao no servico (atestados) ->
#   SolicitarTransferencia (o cc_transferencia confere a assinatura do servico;
#   pedido ja em AGUARDANDO_PAGAMENTO, veiculo reservado) -> segunda reserva
#   recusada
# Antes do fluxo feliz, recusados pelo servico (sem atestado): CNH do comprador
# revogada depois da prova, DID do comprador desativado na indy_besu e (so na
# poc) comprador sem carteira no servico; a emissao da nova CRLV depois do
# pagamento exige DIDs ativos e a carteira do comprador. Recusados pelo
# chaincode sem reservar o veiculo: atestado adulterado, atestado de outro papel
# ou de outra placa e atestado ja usado.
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

# prova da carteira no papel, como vai ao servico: {pedido, prova, assinatura}
# Uso: prova <carteira> <papel> [placa]
prova() {
	local p r
	p="$(chama POST /pedidos "$(jq -cn --arg p "$2" --arg placa "${3:-$PLACA}" '{papel: $p, placa: $placa}')")"
	r="$(chama POST /provar "$(jq -cn --arg c "$1" --argjson p "$(jq -c .pedido <<<"$p")" '{carteira: $c, pedido: $p}')")"
	jq -cn --arg id "$(jq -r .id <<<"$p")" --argjson r "$r" '{pedido: $id, prova: $r.prova, assinatura: $r.assinatura}'
}

# veredito do servico para a prova
verifica() {
	chama POST /verificar "$1"
}

# atestado da prova, como vai para o chaincode (vazio se recusada)
# Uso: atestado <carteira> <papel> [placa]
atestado() {
	verifica "$(prova "$@")" | jq -c '.atestado // empty'
}

veiculo() {
	cc_query cc_veiculo "{\"function\":\"GetVeiculo\",\"Args\":[\"$1\"]}" | jq -r .situacao
}

# Uso: solicitar <placa> <atestado do vendedor> <atestado do comprador>
solicitar() {
	cc_invoke cc_transferencia "$(jq -cn --arg p "$1" --arg pv "$2" --arg pc "$3" \
		'{function: "SolicitarTransferencia", Args: [$p, "ANONCREDS", $pv, $pc, "50000000000"]}')"
}

# Uso: recusado_no_servico <descricao> <prova> <motivo esperado>: sem atestado,
# nada vai ao Fabric
recusado_no_servico() {
	local v
	v="$(verifica "$2")"
	confere "$1: recusa pelo servico" \
		"$(jq -r 'if .valida == false then (.motivo // "") else "aceita" end' <<<"$v" | grep -o "$3" | head -1)" "$3"
	confere "$1: sem atestado" "$(jq -r 'has("atestado")' <<<"$v")" "false"
}

# Uso: recusado <descricao> <atestado do vendedor> <atestado do comprador> <motivo esperado>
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
confere "chave dos atestados = chave do servico" "$(jq -r .chaveServico <<<"$CONFIG")" "$(chama GET /chave | jq -r .chave)"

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
recusado_no_servico "a CNH revogada" "$P_REVOGADO" "estado de revogacao desatualizado"

infoln "DID do comprador desativado na indy_besu depois da prova"
P_DESATIVADO="$(prova "$DESATIVADO" comprador)"
DID_DESATIVADO="$(jq -r .did "$CARTEIRAS_DIR/$DESATIVADO.json")"
# did:ethr desativado = dono trocado para o endereco zero, pelo proprio dono
cast send --rpc-url "$INDY_RPC" --legacy --gas-price 0 \
	--private-key "$(jq -r .chave "$CARTEIRAS_DIR/$DESATIVADO.json")" \
	"$DID_REGISTRY" "changeOwner(address,address)" "${DID_DESATIVADO##*:}" \
	0x0000000000000000000000000000000000000000 >>"$LOG" 2>&1
confere "DID desativado no servico" "$(chama GET "/dids/$DID_DESATIVADO" | jq -r .metadados.deactivated)" "true"
recusado_no_servico "o DID do comprador desativado" "$P_DESATIVADO" "DID desativado"

infoln "Comprador sem carteira no servico (so na poc: a nova CRLV nao teria destino)"
P_SEM_CARTEIRA="$(prova "$SEM_CARTEIRA" comprador)"
rm -f "$CARTEIRAS_DIR/$SEM_CARTEIRA.json"
recusado_no_servico "o comprador sem carteira" "$P_SEM_CARTEIRA" "nenhuma carteira com o DID"

infoln "Atestados recusados pelo chaincode"
A_VENDEDOR="$(atestado "$VENDEDOR" vendedor)"
A_COMPRADOR="$(atestado "$COMPRADOR" comprador)"
confere "atestados emitidos pelo servico" "$([[ -n "$A_VENDEDOR" && -n "$A_COMPRADOR" ]] && echo sim)" "sim"
ADULTERADO="$(jq -c --arg d "$DID_COMPRADOR" '.dados |= (fromjson | .titular = $d | tojson)' <<<"$A_VENDEDOR")"
recusado "o atestado adulterado" "$ADULTERADO" "$A_COMPRADOR" "ATESTADO_INVALIDO: assinatura"
recusado "o atestado do comprador como vendedor" "$A_COMPRADOR" "$A_COMPRADOR" "ATESTADO_INVALIDO: atestado de"
recusado "o comprador atestado para outra placa" "$A_VENDEDOR" "$(atestado "$COMPRADOR" comprador OUT0R00)" \
	"PLACA_DIVERGENTE: o atestado do comprador"

infoln "SolicitarTransferencia (atestados do servico conferidos pelo cc_transferencia, reserva no cc_veiculo por C2C)"
solicitar "$PLACA" "$A_VENDEDOR" "$A_COMPRADOR"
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

infoln "Mesmos atestados de novo"
if solicitar "$PLACA" "$A_VENDEDOR" "$A_COMPRADOR"; then
	errorln "os atestados ja usados deveriam ser recusados"
	FALHAS=$((FALHAS + 1))
else
	confere "recusa" "$(grep -o 'PROVA_REUTILIZADA' "$LOG" | tail -1)" "PROVA_REUTILIZADA"
fi

infoln "Segunda reserva da mesma placa (provas novas)"
if solicitar "$PLACA" "$(atestado "$VENDEDOR" vendedor)" "$(atestado "$COMPRADOR" comprador)"; then
	errorln "a segunda SolicitarTransferencia deveria ser recusada"
	FALHAS=$((FALHAS + 1))
else
	confere "recusa" "$(grep -o 'VEICULO_RESERVADO' "$LOG" | tail -1)" "VEICULO_RESERVADO"
fi

rm -f "$CARTEIRAS_DIR/$VENDEDOR.json" "$CARTEIRAS_DIR/$COMPRADOR.json" "$CARTEIRAS_DIR/$REVOGADO.json" \
	"$CARTEIRAS_DIR/$DESATIVADO.json"
fim_do_teste "Fluxo feliz confere."
