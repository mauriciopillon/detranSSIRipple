#!/usr/bin/env bash
# Teste do channel de pagamento XRPLEVM <-> Fabric pelo cc_ibc (sem o pedido):
#   VP com transacao EVM assinada (alice -> bob, 1 XRP, xrplevm/scripts/create_vp.py)
#   -> cc_ibc.EnviarPagamento pela porta fabric-events -> relay -> a XRPLEVM executa
#   -> ack -> ConsultarPagamento em ACK com status success e hash; saldo do bob
#   +1 XRP; a transacao existe na XRPLEVM; reenviar a mesma VP e recusado.
# Uso: ./teste_canal_pagamento.sh   (make channel-pagamento; o make
#      teste-canal-pagamento liga o cc_ibc como remetente da porta durante o teste)

set -euo pipefail

TEST_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$TEST_DIR/../env.sh"
source "$TEST_DIR/../../fabric_indy/test/fabric_utils.sh"

XRPLEVM_RPC="${XRPLEVM_RPC:-http://127.0.0.1:8545}"
XRPLEVM_PY="${XRPLEVM_PY:-$PROJETO/xrplevm/.venv/bin/python}"
SCRIPTS_XRPLEVM="$PROJETO/xrplevm/scripts"
RELAYER_CONTAINER="${RELAYER_CONTAINER:-relayer_xrpl_fabric}"
LOG="${LOG:-$RLY_HOME/teste_canal_pagamento.log}"
SUFIXO="$(date +%H%M%S)"
ID_PEDIDO="TRF-T49-$SUFIXO"
VP_FILE="$SCRIPTS_XRPLEVM/teste_canal_$SUFIXO.local.json"
PORTA="fabric-events"

relay_pacotes() {
	"${RLY[@]}" tx relay "$PATH_NAME" >>"$LOG" 2>&1
}

relay_acks() {
	"${RLY[@]}" tx relay-acknowledgements "$PATH_NAME" >>"$LOG" 2>&1
}

consultar() {
	cc_query cc_ibc "$(jq -cn --arg id "$1" '{function: "ConsultarPagamento", Args: [$id]}')"
}

: >"$LOG"
if [[ "$(docker inspect -f '{{.State.Running}}' "$RELAYER_CONTAINER" 2>/dev/null)" == "true" ]]; then
	detail "Parando o relayer em container durante o teste..."
	docker stop "$RELAYER_CONTAINER" >/dev/null
	trap 'docker start "$RELAYER_CONTAINER" >/dev/null; rm -f "$VP_FILE"' EXIT
else
	trap 'rm -f "$VP_FILE"' EXIT
fi

CANAL="$("${RLY[@]}" paths list --json 2>/dev/null | jq -r --arg p "$PATH_NAME" '.[$p].dst["channel-id"] // empty')"
if [[ -z "$CANAL" ]]; then
	errorln "Path $PATH_NAME sem channel no Fabric: rode make channel-pagamento"
	exit 1
fi
BOB="$(jq -r '.accounts[] | select(.name == "bob") | .evm_address' "$XRPLEVM_MODULE/config/user-accounts.json")"
infoln "Teste do channel de pagamento ($PORTA/$CANAL no Fabric, log em $LOG)"

infoln "VP alice -> bob (1 XRP) do pedido $ID_PEDIDO"
BOB_ANTES="$(cast balance "$BOB" --rpc-url "$XRPLEVM_RPC")"
(cd "$SCRIPTS_XRPLEVM" && ID_PEDIDO="$ID_PEDIDO" OUTPUT_FILE="$(basename "$VP_FILE")" "$XRPLEVM_PY" create_vp.py >>"$LOG")
ID="$(jq -r .payment.id_pedido "$VP_FILE")"
confere "id_pedido = keccak256 do id textual" "$ID" "$(cast keccak "$ID_PEDIDO")"

TIMEOUT_NS=$((($(date +%s) + 3600) * 1000000000))
ENVIO="$(jq -cn --arg c "$CANAL" --arg vp "$(jq -c . "$VP_FILE")" --arg t "$TIMEOUT_NS" \
	'{function: "EnviarPagamento", Args: [$c, $vp, $t]}')"
cc_invoke cc_ibc "$ENVIO"
SEQ="$(consultar "$ID" | jq -r .sequencia)"
confere "pagamento enviado (sequencia $SEQ)" "$(consultar "$ID" | jq -r .estado)" "PENDENTE"

infoln "Relay do pacote e do ack"
relay_pacotes
for _ in $(seq 1 10); do
	relay_acks
	[[ "$(consultar "$ID" | jq -r .estado)" == "ACK" ]] && break
	sleep 3
done
RES="$(consultar "$ID")"
detail "resultado: $(jq -c . <<<"$RES")"
confere "estado" "$(jq -r .estado <<<"$RES")" "ACK"
confere "execucao na XRPLEVM" "$(jq -r '.resultado.status // .erro_ibc' <<<"$RES")" "success"
HASH="$(jq -r '.resultado.hash // empty' <<<"$RES")"
confere "evento" "$(eventos_recentes 6 | grep -c "^AckRecebido {\"porta\":\"$PORTA\",\"canal\":\"$CANAL\",\"sequencia\":$SEQ}$")" "1"
confere "bob recebeu 1 XRP" "$(python3 -c "import sys; print(int(sys.argv[2]) - int(sys.argv[1]))" \
	"$BOB_ANTES" "$(cast balance "$BOB" --rpc-url "$XRPLEVM_RPC")")" "1000000000000000000"
confere "transacao na XRPLEVM" \
	"$(cast rpc fabric_getTransactionByHash "$HASH" --rpc-url "$XRPLEVM_RPC" 2>/dev/null | jq -r 'if . == null then "nao" else "sim" end')" "sim"

infoln "Reenvio da mesma VP"
if cc_invoke cc_ibc "$ENVIO"; then
	errorln "o reenvio de um pagamento executado deveria ser recusado"
	FALHAS=$((FALHAS + 1))
else
	confere "recusa" "$(grep -o 'transacao ja pendente ou executada' "$LOG" | tail -1)" "transacao ja pendente ou executada"
fi

fim_do_teste "Channel de pagamento confere: VP enviada pelo Fabric e paga na XRPLEVM."
