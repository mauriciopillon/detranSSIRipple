#!/usr/bin/env bash
# Envio do pagamento do pedido pelo cc_transferencia:
#   pedido pelo front (1 XRP; as contas sao os enderecos dos DIDs) -> comprador
#   financiado na XRPLEVM -> VPs assinadas pela carteira do comprador (servico,
#   POST /pagar) que nao pagam este pedido (outro valor, outro destino, outro
#   pedido) sao recusadas sem ir ao cc_ibc -> a VP certa vai ao cc_ibc e o pedido
#   guarda a sequencia, ainda em AGUARDANDO_PAGAMENTO -> segundo envio com o ack
#   pendente recusado -> relay -> a XRPLEVM executa (conta do vendedor +1 XRP)
#   -> novo envio recusado (ja executado). O registro fica com o
#   teste-registro-pagamento; o front fica parado depois do pedido (o backend
#   registraria o pagamento) e volta no fim.
# Uso: ./teste_envio_pagamento.sh   (make up, up-xrplevm, channel-pagamento e
#      configurar-processo)

set -euo pipefail

TEST_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$TEST_DIR/../env.sh"
source "$TEST_DIR/../../fabric_indy/test/fabric_utils.sh"

FRONT="${FRONT:-http://127.0.0.1:50000}"
XRPLEVM_RPC="${XRPLEVM_RPC:-http://127.0.0.1:8545}"
SERVICO="${SERVICO:-http://127.0.0.1:8080}"
RELAYER_CONTAINER="${RELAYER_CONTAINER:-relayer_xrpl_fabric}"
FRONT_CONTAINER="${FRONT_CONTAINER:-detran_frontend}"
CARTEIRAS_DIR="$PROJETO/credenciais/dados/carteiras"
LOG="${LOG:-$RLY_HOME/teste_envio_pagamento.log}"
SUFIXO="$(date +%H%M%S)"
PLACA="PAG${SUFIXO}"
VENDEDOR="pg-vendedor-$SUFIXO"
COMPRADOR="pg-comprador-$SUFIXO"
VALOR="1000000000000000000" # 1 XRP em axrp

limpar() {
	docker start "$FRONT_CONTAINER" >/dev/null
	rm -f "$CARTEIRAS_DIR/$VENDEDOR.json" "$CARTEIRAS_DIR/$COMPRADOR.json"
}

# espera o front responder (religado por outro teste ou por este)
esperar_front() {
	for _ in $(seq 1 30); do
		curl -sf "$FRONT/api/transferencias/escuta" >/dev/null && return
		sleep 2
	done
}

api() {
	curl -sf -X "$1" "$FRONT/api$2" -H 'Content-Type: application/json' ${3:+-d "$3"}
}

# VP assinada pela carteira do comprador; Uso: vp [id] [destino] [valor]
# (padrao: o pagamento deste pedido)
vp() {
	curl -sf -X POST "$SERVICO/pagar" -H 'Content-Type: application/json' \
		-d "$(jq -cn --arg c "$COMPRADOR" --arg id "${1:-$ID_PAG}" --arg d "${2:-$CONTA_VENDEDOR}" \
			--arg v "${3:-$VALOR}" '{carteira: $c, idPagamento: $id, destino: $d, valor: $v}')" | jq -c .vp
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
esperar_front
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
infoln "Envio do pagamento pelo cc_transferencia (canal $CANAL, log em $LOG)"

infoln "Pedido pelo front (1 XRP) e comprador financiado"
DID_VENDEDOR="$(api POST /identidades/carteiras "{\"nome\":\"$VENDEDOR\"}" | jq -r .did)"
DID_COMPRADOR="$(api POST /identidades/carteiras "{\"nome\":\"$COMPRADOR\"}" | jq -r .did)"
CONTA_VENDEDOR="${DID_VENDEDOR##*:}"
SALDO_XRP=10 "$PROJETO/xrplevm/scripts/financiar_carteiras.sh" "$COMPRADOR" >>"$LOG"
api POST /identidades/emitir "$(jq -cn --arg c "$VENDEDOR" '{tipo: "CNH", carteira: $c, categoria: "B", validade: "2031-01-01"}')" >/dev/null
CRLV="$(api POST /identidades/emitir "$(jq -cn --arg c "$VENDEDOR" --arg p "$PLACA" '{tipo: "CRLV", carteira: $c, placa: $p, validade: "2027-01-01"}')" | jq -r .id)"
api POST /identidades/emitir "$(jq -cn --arg c "$COMPRADOR" '{tipo: "CNH", carteira: $c, categoria: "B", validade: "2030-01-01"}')" >/dev/null
api POST /veiculos "$(jq -cn --arg p "$PLACA" --arg d "$DID_VENDEDOR" --arg c "$CRLV" \
	'{placa: $p, modelo: "Gol", anoFabricacao: "2020", cor: "Prata", didProprietario: $d, vcCRLVID: $c}')" >>"$LOG"
PEDIDO="$(api POST /transferencias/pedidos "$(jq -cn --arg p "$PLACA" --arg v "$VENDEDOR" --arg c "$COMPRADOR" \
	--arg valor "$VALOR" '{placa: $p, carteiraVendedor: $v, carteiraComprador: $c, valorVeiculo: $valor}')" |
	jq -r .pedidoID)"
ID_PAG="$(pedido | jq -r .idPagamento)"
confere "pedido $PEDIDO" "$(pedido | jq -r .estado)" "AGUARDANDO_PAGAMENTO"
# sem o front: o backend registraria o pagamento antes do teste
docker stop "$FRONT_CONTAINER" >/dev/null
confere "contas = enderecos dos DIDs" "$(pedido | jq -r '"\(.contaXRPLOrigem) \(.contaXRPLComprador)"' | tr A-F a-f)" \
	"$CONTA_VENDEDOR ${DID_COMPRADOR##*:}"

infoln "VPs que nao pagam este pedido"
recusa "outro valor" "$(vp "" "" 2000000000000000000)" "VP_PAGAMENTO_INVALIDA"
recusa "outro destino" "$(vp "" "${DID_COMPRADOR##*:}")" "VP_PAGAMENTO_INVALIDA"
recusa "outro pedido" "$(vp "$(cast keccak "$PEDIDO-outro")")" "VP_PAGAMENTO_INVALIDA"
confere "nada enviado" "$(pedido | jq -r .seqPagamento)" "0"

infoln "VP do pedido"
VP="$(vp)"
VENDEDOR_ANTES="$(cast balance "$CONTA_VENDEDOR" --rpc-url "$XRPLEVM_RPC")"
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
	"$VENDEDOR_ANTES" "$(cast balance "$CONTA_VENDEDOR" --rpc-url "$XRPLEVM_RPC")")" "$VALOR"
recusa "novo envio depois de executado" "$VP" "PAGAMENTO_FEITO"
confere "pedido ainda aguarda o registro do pagamento" "$(pedido | jq -r '"\(.estado) \(.seqPagamento)"')" "AGUARDANDO_PAGAMENTO $SEQ"

fim_do_teste "Envio do pagamento confere: so a VP que paga o pedido vai a XRPLEVM."
