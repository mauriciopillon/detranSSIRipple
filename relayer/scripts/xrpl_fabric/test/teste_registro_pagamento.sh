#!/usr/bin/env bash
# Registro do pagamento no cc_transferencia, ate a execucao do contrato:
#   pedido pelo front (1 XRP) com a carteira do comprador ainda sem saldo na
#   XRPLEVM -> VP assinada pela carteira (servico, POST /pagar) e enviada -> a
#   XRPLEVM rejeita (sem saldo, nonce intacto) -> RegistrarPagamento: nao pago,
#   mesma transacao, pedido aguardando o pagamento -> comprador financiado ->
#   a mesma VP vai de novo -> success -> RegistrarPagamento: pago, hash
#   gravado e pedido de emissao enviado na mesma transacao (AGUARDANDO_CRLV) ->
#   relayer e oraculo emitem a nova CRLV e o backend do front, de volta, conclui
#   (CONCLUIDO). O front fica parado no registro: o backend registraria antes. -> registrar de novo e recusado.
# O reverted (transacao nova com o id da nova tentativa) e o timeout ficam com o
# fluxo-pagamento.
# Uso: ./teste_registro_pagamento.sh   (make up, up-xrplevm, channel-pagamento e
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
LOG="${LOG:-$RLY_HOME/teste_registro_pagamento.log}"
PRAZO_CONCLUSAO_SEG="${PRAZO_CONCLUSAO_SEG:-180}"
SUFIXO="$(date +%H%M%S)"
PLACA="REG${SUFIXO}"
VENDEDOR="rg-vendedor-$SUFIXO"
COMPRADOR="rg-comprador-$SUFIXO"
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

pedido() {
	cc_query cc_transferencia "$(jq -cn --arg p "$PEDIDO" '{function: "ConsultarPedido", Args: [$p]}')"
}

consultar() {
	cc_query cc_ibc "$(jq -cn --arg id "$(pedido | jq -r .idPagamento)" '{function: "ConsultarPagamento", Args: [$id]}')"
}

enviar() {
	cc_invoke cc_transferencia "$(jq -cn --arg p "$PEDIDO" --arg vp "$VP" '{function: "EnviarPagamento", Args: [$p, $vp]}')"
}

# RegistrarPagamento; imprime o resultado (o payload vem no log INFO do chaincodeCmd).
# Repete no MVCC_READ_CONFLICT (o relayer escreve no mesmo bloco)
registrar() {
	local saida
	for _ in 1 2 3; do
		saida="$(FABRIC_LOGGING_SPEC='chaincodeCmd=info:error' "$INVOCAR" "$USUARIO" cc_transferencia \
			"$(jq -cn --arg p "$PEDIDO" '{function: "RegistrarPagamento", Args: [$p]}')" 2>&1 || true)"
		echo "$saida" >>"$LOG"
		grep -q MVCC_READ_CONFLICT <<<"$saida" || break
		sleep 2
	done
	grep -o 'payload:".*"' <<<"$saida" | sed 's/^payload:"//; s/"$//; s/\\"/"/g' || true
}

# relay do pacote e do ack do pagamento atual
relay() {
	"${RLY[@]}" tx relay "$PATH_NAME" >>"$LOG" 2>&1
	for _ in $(seq 1 10); do
		"${RLY[@]}" tx relay-acknowledgements "$PATH_NAME" >>"$LOG" 2>&1
		[[ "$(consultar | jq -r .estado)" == "ACK" ]] && return
		sleep 3
	done
}

saldo() {
	cast balance "$1" --rpc-url "$XRPLEVM_RPC"
}

: >"$LOG"
esperar_front
if [[ "$(docker inspect -f '{{.State.Running}}' "$RELAYER_CONTAINER" 2>/dev/null)" == "true" ]]; then
	detail "Parando o relayer do pagamento durante o teste..."
	docker stop "$RELAYER_CONTAINER" >/dev/null
	trap 'docker start "$RELAYER_CONTAINER" >/dev/null; limpar' EXIT
else
	trap limpar EXIT
fi

if [[ -z "$(cc_query cc_transferencia '{"function":"ConsultarConfig","Args":[]}' | jq -r .canalPagamento)" ]]; then
	errorln "Processo sem canalPagamento: rode make channel-pagamento e make configurar-processo"
	exit 1
fi
infoln "Registro do pagamento (log em $LOG)"

infoln "Pedido pelo front (1 XRP), comprador sem saldo na XRPLEVM"
DID_VENDEDOR="$(api POST /identidades/carteiras "{\"nome\":\"$VENDEDOR\"}" | jq -r .did)"
DID_COMPRADOR="$(api POST /identidades/carteiras "{\"nome\":\"$COMPRADOR\"}" | jq -r .did)"
CONTA_VENDEDOR="${DID_VENDEDOR##*:}"
CONTA_COMPRADOR="${DID_COMPRADOR##*:}"
api POST /identidades/emitir "$(jq -cn --arg c "$VENDEDOR" '{tipo: "CNH", carteira: $c, categoria: "B", validade: "2031-01-01"}')" >/dev/null
CRLV="$(api POST /identidades/emitir "$(jq -cn --arg c "$VENDEDOR" --arg p "$PLACA" '{tipo: "CRLV", carteira: $c, placa: $p, validade: "2027-01-01"}')" | jq -r .id)"
api POST /identidades/emitir "$(jq -cn --arg c "$COMPRADOR" '{tipo: "CNH", carteira: $c, categoria: "B", validade: "2030-01-01"}')" >/dev/null
api POST /veiculos "$(jq -cn --arg p "$PLACA" --arg d "$DID_VENDEDOR" --arg c "$CRLV" \
	'{placa: $p, modelo: "Gol", anoFabricacao: "2020", cor: "Prata", didProprietario: $d, vcCRLVID: $c}')" >>"$LOG"
PEDIDO="$(api POST /transferencias/pedidos "$(jq -cn --arg p "$PLACA" --arg v "$VENDEDOR" --arg c "$COMPRADOR" \
	--arg valor "$VALOR" '{placa: $p, carteiraVendedor: $v, carteiraComprador: $c, valorVeiculo: $valor}')" |
	jq -r .pedidoID)"
confere "pedido $PEDIDO (tentativa 1)" "$(pedido | jq -r '"\(.estado) \(.tentativaPagamento)"')" "AGUARDANDO_PAGAMENTO 1"
# sem o front: o backend registraria o pagamento antes do teste
docker stop "$FRONT_CONTAINER" >/dev/null

infoln "VP da carteira do comprador, sem saldo ($CONTA_COMPRADOR: $(saldo "$CONTA_COMPRADOR") axrp)"
PAGO="$(curl -sf -X POST "$SERVICO/pagar" -H 'Content-Type: application/json' \
	-d "$(pedido | jq -c --arg c "$COMPRADOR" '{carteira: $c, idPagamento: .idPagamento, destino: .contaXRPLOrigem, valor: .valorVeiculo}')")"
VP="$(jq -c .vp <<<"$PAGO")"
confere "assinada pela conta do DID do comprador" "$(jq -r .conta <<<"$PAGO")" "$CONTA_COMPRADOR"
enviar
SEQ1="$(pedido | jq -r .seqPagamento)"
confere "ainda sem ack: registro recusado" "$(registrar >/dev/null; tail -5 "$LOG" | grep -o PAGAMENTO_PENDENTE | tail -1)" "PAGAMENTO_PENDENTE"
relay
confere "XRPLEVM rejeitou" "$(consultar | jq -r .resultado.status)" "rejected"
REG="$(registrar)"
detail "registro: $REG"
confere "nao pago, reenviar a mesma transacao" "$(jq -r '"\(.pago) \(.status) \(.reenvio)"' <<<"$REG")" "false rejected MESMA_TRANSACAO"
confere "pedido aguarda o pagamento, mesma tentativa" "$(pedido | jq -r '"\(.estado) \(.tentativaPagamento) \(.seqPagamento) \(.hashPagamento)"')" \
	"AGUARDANDO_PAGAMENTO 1 $SEQ1 "

infoln "Comprador financiado e a mesma VP vai de novo"
SALDO_XRP=10 "$PROJETO/xrplevm/scripts/financiar_carteiras.sh" "$COMPRADOR" >>"$LOG"
VENDEDOR_ANTES="$(saldo "$CONTA_VENDEDOR")"
enviar
confere "novo pacote" "$(pedido | jq -r '.seqPagamento > '"$SEQ1")" "true"
relay
RES="$(consultar)"
confere "XRPLEVM executou a transacao da carteira" "$(jq -r '"\(.resultado.status) \(.resultado.hash)"' <<<"$RES")" "success $(jq -r .hash <<<"$PAGO")"
confere "vendedor recebeu o valor do veiculo na conta do DID" "$(python3 -c "import sys; print(int(sys.argv[2]) - int(sys.argv[1]))" \
	"$VENDEDOR_ANTES" "$(saldo "$CONTA_VENDEDOR")")" "$VALOR"
REG="$(registrar)"
detail "registro: $REG"
confere "pago" "$(jq -r '"\(.pago) \(.status)"' <<<"$REG")" "true success"
confere "hash gravado e emissao pedida" "$(pedido | jq -r '"\(.estado) \(.hashPagamento) \(.seqEmissao > 0)"')" \
	"AGUARDANDO_CRLV $(jq -r .resultado.hash <<<"$RES") true"

infoln "Execucao: nova CRLV e conclusao pelo backend (ate ${PRAZO_CONCLUSAO_SEG}s)"
docker start "$FRONT_CONTAINER" >/dev/null
esperar_front
FIM=$((SECONDS + PRAZO_CONCLUSAO_SEG))
while [[ "$(pedido | jq -r .estado)" != "CONCLUIDO" ]] && ((SECONDS < FIM)); do
	sleep 3
done
confere "pedido concluido" "$(pedido | jq -r .estado)" "CONCLUIDO"
confere "veiculo do comprador" "$(api GET "/veiculos/$PLACA" | jq -r .didProprietario)" "$DID_COMPRADOR"
confere "registrar de novo recusado" "$(registrar >/dev/null; tail -5 "$LOG" | grep -o ESTADO_INVALIDO | tail -1)" "ESTADO_INVALIDO"

fim_do_teste "Registro do pagamento confere: so o pagamento executado leva a emissao da nova CRLV."
