#!/usr/bin/env bash
# Pagamento de ponta a ponta pelo front, com o backend registrando cada resultado:
#   pedido (1 XRP) -> Pagar com o comprador sem saldo: a XRPLEVM rejeita e o
#   backend registra (mesma transacao, tentativa 1) -> conta do vendedor delegada
#   (EIP-7702) a um contrato que reverte e comprador financiado -> Reenviar
#   pagamento: a XRPLEVM executa e reverte (taxa cobrada, id reservado) e o
#   backend registra (tentativa 2, id novo, sem VP) -> delegacao desfeita; relayer
#   do pagamento parado e timeout curto -> Pagar (VP nova, id da tentativa 2) ->
#   o pacote expira -> o relayer volta e leva o timeout ao Fabric -> o backend
#   registra o TIMEOUT e reenvia a mesma VP -> success -> AGUARDANDO_CRLV ->
#   relayer e oraculo emitem a nova CRLV -> o backend conclui (CONCLUIDO).
# Na XRPLEVM (eventos fabric_signed_transaction): rejected e reverted com o id
# da tentativa 1 e um unico success com o da 2; o vendedor recebe o valor uma vez.
# Auditoria: validades e ids das CNHs fora das tres chains; DID do comprador,
# placa e CRLV no Fabric e na indy_besu (emissao), nunca na XRPLEVM.
# Uso: ./fluxo_pagamento.sh   (make up, up-xrplevm, channel-pagamento,
#      configurar-processo, up-relayer-pagamento e up-front)

set -euo pipefail

TEST_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$TEST_DIR/../env.sh"
source "$TEST_DIR/../../fabric_indy/test/fabric_utils.sh"

FRONT="${FRONT:-http://127.0.0.1:50000}"
XRPLEVM_RPC="${XRPLEVM_RPC:-http://127.0.0.1:8545}"
INDY_RPC="${INDY_RPC:-http://127.0.0.1:8645}"
RELAYER_CONTAINER="${RELAYER_CONTAINER:-relayer_xrpl_fabric}"
FRONT_CONTAINER="${FRONT_CONTAINER:-detran_frontend}"
CONFIGURAR="$PROJETO/fabric/identidades/configurar_processo.sh"
FINANCIAR="$PROJETO/xrplevm/scripts/financiar_carteiras.sh"
CONTAS="$XRPLEVM_MODULE/config/user-accounts.json"
CARTEIRAS_DIR="$PROJETO/credenciais/dados/carteiras"
LOG="${LOG:-$RLY_HOME/fluxo_pagamento.log}"
TIMEOUT_CURTO="${TIMEOUT_CURTO:-20}"
PRAZO_SEG="${PRAZO_SEG:-180}"
SUFIXO="$(date +%H%M%S)"
PLACA="FPG${SUFIXO}"
VENDEDOR="fp-vendedor-$SUFIXO"
COMPRADOR="fp-comprador-$SUFIXO"
VALOR="1000000000000000000" # 1 XRP em axrp
# dados do teste: as validades sao o "dado pessoal" procurado nas chains
VAL_CNH_VENDEDOR="2031-03-17"
VAL_CNH_COMPRADOR="2030-09-23"
VAL_CRLV="2027-04-29"
# runtime de um contrato que reverte qualquer chamada (PUSH1 0 PUSH1 0 REVERT)
CONTRATO_RECUSA="0x6005600c60003960056000f360006000fd"
SEM_DELEGACAO="0x0000000000000000000000000000000000000000"
DEAD="0x000000000000000000000000000000000000dEaD"

AUDITORIA="$(mktemp -d)"

# falhe onde falhar: relayer de volta, timeout longo na config e sem as carteiras
restaurar() {
	docker start "$RELAYER_CONTAINER" >/dev/null 2>&1 || true
	"$CONFIGURAR" >>"$LOG" 2>&1 || true
	rm -f "$CARTEIRAS_DIR/$VENDEDOR.json" "$CARTEIRAS_DIR/$COMPRADOR.json"
	rm -rf "$AUDITORIA"
}
trap restaurar EXIT

api() {
	curl -sf -X "$1" "$FRONT/api$2" -H 'Content-Type: application/json' ${3:+-d "$3"}
}

pedido() {
	cc_query cc_transferencia "$(jq -cn --arg p "$PEDIDO" '{function: "ConsultarPedido", Args: [$p]}')"
}

saldo() {
	cast balance "$1" --rpc-url "$XRPLEVM_RPC"
}

# espera o backend registrar "<status>" deste pedido (log da escuta)
# Uso: esperar_registro <status>
esperar_registro() {
	local fim=$((SECONDS + PRAZO_SEG))
	until docker logs "$FRONT_CONTAINER" 2>&1 | grep -qF "$PEDIDO: pagamento $1"; do
		((SECONDS < fim)) || return 0
		sleep 2
	done
}

# quantos registros "<status>" deste pedido o backend fez
registros() {
	docker logs "$FRONT_CONTAINER" 2>&1 | grep -cF "$PEDIDO: pagamento $1" || true
}

# delega a conta do vendedor (EIP-7702) a <contrato> ou desfaz com o endereco zero
# Uso: delegar <contrato>
delegar() {
	cast send --private-key "$CHAVE_VENDEDOR" --rpc-url "$XRPLEVM_RPC" --gas-limit 100000 \
		--auth "$1" "$DEAD" >>"$LOG" 2>&1
}

# espera o front responder (religado por outro teste)
esperar_front() {
	for _ in $(seq 1 30); do
		curl -sf "$FRONT/api/transferencias/escuta" >/dev/null && return
		sleep 2
	done
}

: >"$LOG"
esperar_front
if [[ -z "$(cc_query cc_transferencia '{"function":"ConsultarConfig","Args":[]}' | jq -r .canalPagamento)" ]]; then
	errorln "Processo sem canalPagamento: rode make channel-pagamento e make configurar-processo"
	exit 1
fi
infoln "Pagamento de ponta a ponta pelo front (placa $PLACA, log em $LOG)"
confere "escuta do backend" "$(api GET /transferencias/escuta | jq -r .conectada)" "true"
inicio_auditoria

infoln "Pedido pelo front (1 XRP), comprador sem saldo na XRPLEVM"
DID_VENDEDOR="$(api POST /identidades/carteiras "{\"nome\":\"$VENDEDOR\"}" | jq -r .did)"
DID_COMPRADOR="$(api POST /identidades/carteiras "{\"nome\":\"$COMPRADOR\"}" | jq -r .did)"
CHAVE_VENDEDOR="$(jq -r .chave "$CARTEIRAS_DIR/$VENDEDOR.json")"
emitir() {
	api POST /identidades/emitir "$1" | jq -r .id
}
CNH_V="$(emitir "$(jq -cn --arg c "$VENDEDOR" --arg v "$VAL_CNH_VENDEDOR" '{tipo: "CNH", carteira: $c, categoria: "B", validade: $v}')")"
CRLV="$(emitir "$(jq -cn --arg c "$VENDEDOR" --arg p "$PLACA" --arg v "$VAL_CRLV" '{tipo: "CRLV", carteira: $c, placa: $p, validade: $v}')")"
CNH_C="$(emitir "$(jq -cn --arg c "$COMPRADOR" --arg v "$VAL_CNH_COMPRADOR" '{tipo: "CNH", carteira: $c, categoria: "B", validade: $v}')")"
api POST /veiculos "$(jq -cn --arg p "$PLACA" --arg d "$DID_VENDEDOR" --arg c "$CRLV" \
	'{placa: $p, modelo: "Gol", anoFabricacao: "2020", cor: "Prata", didProprietario: $d, vcCRLVID: $c}')" >>"$LOG"
PEDIDO="$(api POST /transferencias/pedidos "$(jq -cn --arg p "$PLACA" --arg v "$VENDEDOR" --arg c "$COMPRADOR" \
	--arg valor "$VALOR" '{placa: $p, carteiraVendedor: $v, carteiraComprador: $c, valorVeiculo: $valor}')" |
	jq -r .pedidoID)"
CONTA_VENDEDOR="$(pedido | jq -r .contaXRPLOrigem)"
CONTA_COMPRADOR="$(pedido | jq -r .contaXRPLComprador)"
ID1="$(pedido | jq -r .idPagamento)"
confere "pedido $PEDIDO (tentativa 1)" "$(pedido | jq -r '"\(.estado) \(.tentativaPagamento)"')" "AGUARDANDO_PAGAMENTO 1"
confere "comprador sem saldo" "$(saldo "$CONTA_COMPRADOR")" "0"

infoln "Pagar sem saldo: a XRPLEVM rejeita"
HASH1="$(api POST "/transferencias/pedidos/$PEDIDO/pagar" | jq -r .hash)"
SEQ1="$(pedido | jq -r .seqPagamento)"
esperar_registro rejected
confere "backend registrou" "$(registros rejected)" "1"
confere "resultado no cc_ibc (detalhe do front)" "$(api GET "/transferencias/pedidos/$PEDIDO" | jq -r '"\(.pagamento.resultado.status) \(.pagamento.resultado.hash)"')" "rejected $HASH1"
confere "pedido aguarda, mesma tentativa e transacao" "$(pedido | jq -r '"\(.estado) \(.tentativaPagamento) \(.seqPagamento) \(.idPagamento)"')" \
	"AGUARDANDO_PAGAMENTO 1 $SEQ1 $ID1"
confere "nonce do comprador intacto" "$(cast nonce "$CONTA_COMPRADOR" --rpc-url "$XRPLEVM_RPC")" "0"

infoln "Conta do vendedor recusa pagamentos (EIP-7702) e comprador financiado"
SALDO_XRP=1 "$FINANCIAR" "$VENDEDOR" >>"$LOG" 2>&1
SALDO_XRP=10 "$FINANCIAR" "$COMPRADOR" >>"$LOG" 2>&1
CHAVE_ALICE="$(jq -r '.accounts[] | select(.name == "alice") | .private_key' "$CONTAS")"
RECUSA="$(cast send --private-key "$CHAVE_ALICE" --rpc-url "$XRPLEVM_RPC" --legacy --json --create "$CONTRATO_RECUSA" | jq -r .contractAddress)"
delegar "$RECUSA"
confere "conta do vendedor delegada" "$(cast code "$CONTA_VENDEDOR" --rpc-url "$XRPLEVM_RPC")" "0xef0100${RECUSA#0x}"
VENDEDOR_ANTES="$(saldo "$CONTA_VENDEDOR")"

infoln "Reenviar pagamento: a XRPLEVM executa e reverte"
api POST "/transferencias/pedidos/$PEDIDO/reenviar-pagamento" >>"$LOG"
esperar_registro reverted
confere "backend registrou" "$(registros reverted)" "1"
confere "tentativa 2 com id novo e sem pacote" "$(pedido | jq -r '"\(.estado) \(.tentativaPagamento) \(.seqPagamento) \(.idPagamento)"')" \
	"AGUARDANDO_PAGAMENTO 2 0 $(cast keccak "$PEDIDO#2")"
confere "nonce do comprador consumido" "$(cast nonce "$CONTA_COMPRADOR" --rpc-url "$XRPLEVM_RPC")" "1"
confere "vendedor nao recebeu" "$(saldo "$CONTA_VENDEDOR")" "$VENDEDOR_ANTES"
ID2="$(pedido | jq -r .idPagamento)"

infoln "Delegacao desfeita; relayer parado e timeout curto (${TIMEOUT_CURTO}s)"
delegar "$SEM_DELEGACAO"
confere "conta do vendedor sem codigo" "$(cast code "$CONTA_VENDEDOR" --rpc-url "$XRPLEVM_RPC")" "0x"
VENDEDOR_ANTES="$(saldo "$CONTA_VENDEDOR")"
docker stop "$RELAYER_CONTAINER" >/dev/null
TIMEOUT_PAGAMENTO_SEG="$TIMEOUT_CURTO" "$CONFIGURAR" >>"$LOG" 2>&1
HASH2="$(api POST "/transferencias/pedidos/$PEDIDO/pagar" | jq -r .hash)"
ENVIO=$SECONDS
SEQ2="$(pedido | jq -r .seqPagamento)"
"$CONFIGURAR" >>"$LOG" 2>&1
confere "pacote da tentativa 2 enviado" "$(pedido | jq -r '"\(.tentativaPagamento) \(.seqPagamento > 0)"')" "2 true"
sleep $((TIMEOUT_CURTO + 5 - (SECONDS - ENVIO) > 0 ? TIMEOUT_CURTO + 5 - (SECONDS - ENVIO) : 0))

infoln "Relayer de volta: timeout, reenvio pelo backend e conclusao (ate ${PRAZO_SEG}s)"
docker start "$RELAYER_CONTAINER" >/dev/null
esperar_registro TIMEOUT
confere "backend registrou o timeout" "$(registros TIMEOUT)" "1"
confere "backend reenviou a VP" "$(docker logs "$FRONT_CONTAINER" 2>&1 | grep -cF "$PEDIDO: VP do pagamento reenviada" || true)" "1"
FIM=$((SECONDS + PRAZO_SEG))
while [[ "$(pedido | jq -r .estado)" != "CONCLUIDO" ]] && ((SECONDS < FIM)); do
	sleep 3
done
confere "pedido concluido" "$(pedido | jq -r .estado)" "CONCLUIDO"
confere "backend registrou o pagamento" "$(registros success)" "1"
confere "outro pacote, mesma transacao" "$(pedido | jq -r '"\(.seqPagamento > '"$SEQ2"') \(.hashPagamento)"')" "true $HASH2"
confere "vendedor recebeu o valor uma vez" "$(python3 -c "import sys; print(int(sys.argv[2]) - int(sys.argv[1]))" \
	"$VENDEDOR_ANTES" "$(saldo "$CONTA_VENDEDOR")")" "$VALOR"
confere "veiculo do comprador" "$(api GET "/veiculos/$PLACA" | jq -r .didProprietario)" "$DID_COMPRADOR"

infoln "Auditoria (blocos gerados durante o teste)"
coleta_auditoria
pagamentos_xrplevm >>"$LOG"
confere "XRPLEVM: tentativa 1" "$(pagamentos_xrplevm | grep -F "$ID1" | cut -d' ' -f2 | paste -sd' ')" "rejected reverted"
confere "XRPLEVM: tentativa 2 executada uma vez" "$(pagamentos_xrplevm | grep -F "$ID2" | cut -d' ' -f2,3 | paste -sd' ')" "success $HASH2"
CONTA_MIN="${CONTA_VENDEDOR,,}"
audita "conta do vendedor (controle)" "${CONTA_MIN#0x}" sim sim sim
audita "DID do comprador" "$DID_COMPRADOR" sim sim nao
audita "placa" "$PLACA" sim sim nao
audita "id da CRLV anterior" "$CRLV" sim sim nao
for v in "$VAL_CNH_VENDEDOR" "$VAL_CNH_COMPRADOR" "$VAL_CRLV"; do
	audita "validade ${v//-/}" "${v//-/}" nao nao nao
done
audita "id $CNH_V" "$CNH_V" nao nao nao
audita "id $CNH_C" "$CNH_C" nao nao nao

fim_do_teste "Pagamento de ponta a ponta confere: rejected, reverted e timeout ate a conclusao, sem dados pessoais nas chains."
