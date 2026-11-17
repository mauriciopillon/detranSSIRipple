#!/usr/bin/env bash
# Envio do pagamento do pedido pelo cc_transferencia:
#   pedido pelo front (vendedor recebe na conta bob da XRPLEVM, 1 XRP) -> VPs
#   que nao pagam este pedido (outro valor, outro destino, outro pedido) sao
#   recusadas sem ir ao cc_ibc -> a VP certa vai ao cc_ibc e o pedido guarda a
#   sequencia, ainda em AGUARDANDO_PAGAMENTO -> segundo envio com o ack pendente
#   recusado -> relay -> a XRPLEVM executa (bob +1 XRP) -> novo envio recusado
#   (ja executado). O registro do pagamento (AGUARDANDO_CRLV) fica para depois.
# Uso: ./teste_envio_pagamento.sh   (make up, up-xrplevm, channel-pagamento e
#      configurar-processo)

set -euo pipefail

TEST_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$TEST_DIR/../env.sh"
source "$TEST_DIR/../../fabric_indy/test/fabric_utils.sh"

FRONT="${FRONT:-http://127.0.0.1:50000}"
XRPLEVM_RPC="${XRPLEVM_RPC:-http://127.0.0.1:8545}"
XRPLEVM_PY="${XRPLEVM_PY:-$PROJETO/xrplevm/.venv/bin/python}"
SCRIPTS_XRPLEVM="$PROJETO/xrplevm/scripts"
RELAYER_CONTAINER="${RELAYER_CONTAINER:-relayer_xrpl_fabric}"
CARTEIRAS_DIR="$PROJETO/credenciais/dados/carteiras"
LOG="${LOG:-$RLY_HOME/teste_envio_pagamento.log}"
SUFIXO="$(date +%H%M%S)"
PLACA="PAG${SUFIXO}"
VENDEDOR="pg-vendedor-$SUFIXO"
COMPRADOR="pg-comprador-$SUFIXO"
VALOR="1000000000000000000" # 1 XRP em axrp
VPS="$(mktemp -d "$SCRIPTS_XRPLEVM/envio_$SUFIXO.XXXX")"

limpar() {
	rm -rf "$VPS"
	rm -f "$CARTEIRAS_DIR/$VENDEDOR.json" "$CARTEIRAS_DIR/$COMPRADOR.json"
}

api() {
	curl -sf -X "$1" "$FRONT/api$2" -H 'Content-Type: application/json' ${3:+-d "$3"}
}

# Uso: vp <arquivo> [VAR=valor ...]: VP alice -> bob, 1 XRP, deste pedido
vp() {
	local arq="$1"
	shift
	(cd "$SCRIPTS_XRPLEVM" && env ID_PEDIDO="$PEDIDO" RECEIVER="$BOB" AMOUNT_XRP=1 "$@" \
		OUTPUT_FILE="$(basename "$VPS")/$arq" "$XRPLEVM_PY" create_vp.py >>"$LOG")
	jq -c . "$VPS/$arq"
}

enviar() {
	cc_invoke cc_transferencia "$(jq -cn --arg p "$PEDIDO" --arg vp "$1" '{function: "EnviarPagamento", Args: [$p, $vp]}')"
}

# Uso: recusa <descricao> <vp> <codigo>
recusa() {
	local linha
	linha=$(($(wc -l <"$LOG") + 1))
	if enviar "$2"; then
		errorln "$1: o envio deveria ser recusado"
		FALHAS=$((FALHAS + 1))
	else
		confere "$1" "$(tail -n +"$linha" "$LOG" | grep -o "$3" | tail -1)" "$3"
	fi
}

pedido() {
	cc_query cc_transferencia "$(jq -cn --arg p "$PEDIDO" '{function: "ConsultarPedido", Args: [$p]}')"
}

consultar() {
	cc_query cc_ibc "$(jq -cn --arg id "$ID_PAG" '{function: "ConsultarPagamento", Args: [$id]}')"
}

: >"$LOG"
if [[ "$(docker inspect -f '{{.State.Running}}' "$RELAYER_CONTAINER" 2>/dev/null)" == "true" ]]; then
	detail "Parando o relayer em container durante o teste..."
	docker stop "$RELAYER_CONTAINER" >/dev/null
	trap 'docker start "$RELAYER_CONTAINER" >/dev/null; limpar' EXIT
else
	trap limpar EXIT
fi

CANAL="$(cc_query cc_transferencia '{"function":"ConsultarConfig","Args":[]}' | jq -r .canalPagamento)"
if [[ -z "$CANAL" ]]; then
	errorln "Processo sem canalPagamento: rode make channel-pagamento e make configurar-processo"
	exit 1
fi
contas="$XRPLEVM_MODULE/config/user-accounts.json"
BOB="$(jq -r '.accounts[] | select(.name == "bob") | .evm_address' "$contas")"
ALICE="$(jq -r '.accounts[] | select(.name == "alice") | .evm_address' "$contas")"
infoln "Envio do pagamento pelo cc_transferencia (canal $CANAL, log em $LOG)"

infoln "Pedido pelo front: vendedor recebe 1 XRP em $BOB"
DID_VENDEDOR="$(api POST /identidades/carteiras "{\"nome\":\"$VENDEDOR\"}" | jq -r .did)"
api POST /identidades/carteiras "{\"nome\":\"$COMPRADOR\"}" >/dev/null
api POST /identidades/emitir "$(jq -cn --arg c "$VENDEDOR" '{tipo: "CNH", carteira: $c, categoria: "B", validade: "2031-01-01"}')" >/dev/null
CRLV="$(api POST /identidades/emitir "$(jq -cn --arg c "$VENDEDOR" --arg p "$PLACA" '{tipo: "CRLV", carteira: $c, placa: $p, validade: "2027-01-01"}')" | jq -r .id)"
api POST /identidades/emitir "$(jq -cn --arg c "$COMPRADOR" '{tipo: "CNH", carteira: $c, categoria: "B", validade: "2030-01-01"}')" >/dev/null
api POST /veiculos "$(jq -cn --arg p "$PLACA" --arg d "$DID_VENDEDOR" --arg c "$CRLV" \
	'{placa: $p, modelo: "Gol", anoFabricacao: "2020", cor: "Prata", didProprietario: $d, vcCRLVID: $c}')" >>"$LOG"
PEDIDO="$(api POST /transferencias/pedidos "$(jq -cn --arg p "$PLACA" --arg v "$VENDEDOR" --arg c "$COMPRADOR" \
	--arg valor "$VALOR" --arg cv "$BOB" --arg cc "$ALICE" \
	'{placa: $p, carteiraVendedor: $v, carteiraComprador: $c, valorVeiculo: $valor, contaXRPLVendedor: $cv, contaXRPLComprador: $cc}')" |
	jq -r .pedidoID)"
ID_PAG="$(pedido | jq -r .idPagamento)"
confere "pedido $PEDIDO" "$(pedido | jq -r .estado)" "AGUARDANDO_PAGAMENTO"

infoln "VPs que nao pagam este pedido"
recusa "outro valor" "$(vp valor.json AMOUNT_XRP=2)" "VP_PAGAMENTO_INVALIDA"
recusa "outro destino" "$(vp destino.json RECEIVER="$ALICE")" "VP_PAGAMENTO_INVALIDA"
recusa "outro pedido" "$(vp outro.json ID_PEDIDO="$PEDIDO-outro")" "VP_PAGAMENTO_INVALIDA"
confere "nada enviado" "$(pedido | jq -r .seqPagamento)" "0"

infoln "VP do pedido"
VP="$(vp certa.json)"
BOB_ANTES="$(cast balance "$BOB" --rpc-url "$XRPLEVM_RPC")"
enviar "$VP"
SEQ="$(pedido | jq -r .seqPagamento)"
confere "pedido com a sequencia do pacote" "$(pedido | jq -r '"\(.estado) \(.seqPagamento > 0)"')" "AGUARDANDO_PAGAMENTO true"
confere "cc_ibc: pacote $SEQ no canal do pedido" "$(consultar | jq -r '"\(.canal) \(.sequencia) \(.estado)"')" "$CANAL $SEQ PENDENTE"
recusa "segundo envio com o ack pendente" "$VP" "PAGAMENTO_EM_ANDAMENTO"

infoln "Relay do pacote e do ack"
"${RLY[@]}" tx relay "$PATH_NAME" >>"$LOG" 2>&1
for _ in $(seq 1 10); do
	"${RLY[@]}" tx relay-acknowledgements "$PATH_NAME" >>"$LOG" 2>&1
	[[ "$(consultar | jq -r .estado)" == "ACK" ]] && break
	sleep 3
done
RES="$(consultar)"
detail "resultado: $(jq -c . <<<"$RES")"
confere "execucao na XRPLEVM" "$(jq -r '.resultado.status // .erro_ibc' <<<"$RES")" "success"
confere "vendedor recebeu o valor do veiculo" "$(python3 -c "import sys; print(int(sys.argv[2]) - int(sys.argv[1]))" \
	"$BOB_ANTES" "$(cast balance "$BOB" --rpc-url "$XRPLEVM_RPC")")" "$VALOR"
recusa "novo envio depois de executado" "$VP" "PAGAMENTO_FEITO"
confere "pedido ainda aguarda o registro do pagamento" "$(pedido | jq -r '"\(.estado) \(.seqPagamento)"')" "AGUARDANDO_PAGAMENTO $SEQ"

fim_do_teste "Envio do pagamento confere: so a VP que paga o pedido vai a XRPLEVM."
