#!/usr/bin/env bash
# Funcoes dos testes do par Fabric<->Indy-Besu

FABRIC_DIR="$(cd "$TEST_DIR/../../../../fabric" && pwd)"
INVOCAR="$FABRIC_DIR/identidades/invocar.sh"
USUARIO="${USUARIO:-svc-detran}"

FALHAS=0

# consulta num chaincode; devolve so o resultado
# Uso: cc_query <chaincode> '<json>'
cc_query() {
	"$INVOCAR" "$USUARIO" "$1" "$2" query 2>/dev/null
}

# invoke sem o log do peer; em erro, a mensagem fica no LOG
# Uso: cc_invoke <chaincode> '<json>'
cc_invoke() {
	FABRIC_LOGGING_SPEC=ERROR "$INVOCAR" "$USUARIO" "$1" "$2" >>"$LOG" 2>&1
}

# Paga o pedido na XRPLEVM pela carteira do comprador e espera o pagamento
# registrado (pedido fora de AGUARDANDO_PAGAMENTO). Com "front", paga pela rota do
# front e o backend registra; sem, a VP sai do servico (POST /pagar), vai pelo
# EnviarPagamento e o proprio teste chama o RegistrarPagamento ate o ack chegar.
# Precisa da XRPLEVM, do channel-pagamento e do relayer do pagamento no ar.
# Uso: pagar_pedido <pedido> <carteira do comprador> [front]
pagar_pedido() {
	local pedido="$1" carteira="$2" via="${3:-}" p vp fim
	SALDO_XRP="${SALDO_XRP_TESTE:-10}" "$FABRIC_DIR/../xrplevm/scripts/financiar_carteiras.sh" "$carteira" >>"$LOG" 2>&1 || return 1
	if [[ "$via" == front ]]; then
		curl -sf -X POST "${FRONT:-http://127.0.0.1:50000}/api/transferencias/pedidos/$pedido/pagar" >>"$LOG" || return 1
	else
		p="$(cc_query cc_transferencia "$(jq -cn --arg p "$pedido" '{function: "ConsultarPedido", Args: [$p]}')")"
		vp="$(curl -sf -X POST "${SERVICO:-http://127.0.0.1:8080}/pagar" -H 'Content-Type: application/json' \
			-d "$(jq -c --arg c "$carteira" '{carteira: $c, idPagamento: .idPagamento, destino: .contaXRPLOrigem, valor: .valorVeiculo}' <<<"$p")" |
			jq -c .vp)" || return 1
		cc_invoke cc_transferencia "$(jq -cn --arg p "$pedido" --arg vp "$vp" '{function: "EnviarPagamento", Args: [$p, $vp]}')" || return 1
	fi
	fim=$((SECONDS + ${PRAZO_PAGAMENTO_SEG:-120}))
	while [[ "$(cc_query cc_transferencia "{\"function\":\"ConsultarPedido\",\"Args\":[\"$pedido\"]}" | jq -r .estado)" == "AGUARDANDO_PAGAMENTO" ]]; do
		((SECONDS < fim)) || return 1
		if [[ "$via" != front ]]; then
			cc_invoke cc_transferencia "{\"function\":\"RegistrarPagamento\",\"Args\":[\"$pedido\"]}" || true
		fi
		sleep 3
	done
}

# eventos de chaincode dos ultimos N blocos do detran-channel, um por linha:
# "<nome> <payload>"
eventos_recentes() {
	local n="$1"
	(
		# o set_env.sh le variaveis que podem nao existir (ZSH_VERSION)
		set +u
		source "$FABRIC_DIR/scripts/set_env.sh" Detran peer0 >/dev/null
		local altura orderer_port orderer_name orderer_ca dir b
		altura="$(peer channel getinfo -c detran-channel 2>/dev/null | sed 's/^Blockchain info: //' | jq -r .height)"
		orderer_port="$(jq -r '.orderers[0].port' "$CONTEXT_FILE")"
		orderer_name="$(jq -r '.orderers[0].name' "$CONTEXT_FILE")"
		orderer_ca="$NETWORK_DIR/organizations/ordererOrganizations/${DOMAIN}/orderers/${orderer_name}.${DOMAIN}/tls/ca.crt"
		dir="$(mktemp -d)"
		for ((b = altura - n; b < altura; b++)); do
			((b < 0)) && continue
			peer channel fetch "$b" "$dir/b.pb" -c detran-channel -o "localhost:$orderer_port" \
				--ordererTLSHostnameOverride "$orderer_name.$DOMAIN" --tls --cafile "$orderer_ca" >/dev/null 2>&1
			configtxlator proto_decode --input "$dir/b.pb" --type common.Block |
				jq -r '.data.data[].payload.data.actions[]?.payload.action.proposal_response_payload.extension.events
					| select(.event_name != null and .event_name != "")
					| "\(.event_name) \(.payload | @base64d)"'
		done
		rm -rf "$dir"
	)
}

# Uso: confere <descricao> <obtido> <esperado>
confere() {
	local descricao="$1" obtido="$2" esperado="$3"
	if [[ "$obtido" == "$esperado" ]]; then
		successln "$descricao: $obtido"
	else
		errorln "$descricao: esperado '$esperado', obtido '$obtido'"
		FALHAS=$((FALHAS + 1))
	fi
}

# confere se o evento "<nome> <payload>" esta nos ultimos 6 blocos
# Uso: confere_evento '<nome> <payload>'
confere_evento() {
	if eventos_recentes 6 | grep -qxF "$1"; then
		successln "evento: $1"
	else
		errorln "evento nao encontrado: $1"
		FALHAS=$((FALHAS + 1))
	fi
}

# channel do lado do Fabric (src) de um path, lido do home do relayer
# Uso: canal_do_path <path>
canal_do_path() {
	"${RLY[@]}" paths list --json 2>/dev/null | jq -r --arg p "$1" '.[$p].src["channel-id"] // empty'
}

# true se o relayer em container (make up-relayer) esta rodando
relayer_em_container() {
	[[ "$(docker inspect -f '{{.State.Running}}' relayer_fabric_indy 2>/dev/null)" == "true" ]]
}

# ============== Auditoria de privacidade ==============
# usam INDY_RPC e a pasta AUDITORIA (fabric/ com os blocos e indy.txt)

# altura do detran-channel (proximo bloco)
altura_fabric() {
	(
		set +u
		source "$FABRIC_DIR/scripts/set_env.sh" Detran peer0 >/dev/null
		peer channel getinfo -c detran-channel 2>/dev/null | sed 's/^Blockchain info: //' | jq -r .height
	)
}

# Uso: blocos_fabric <de> <ate> <pasta>: grava os blocos [de, ate) em <pasta>/<n>.pb
blocos_fabric() {
	(
		set +u
		source "$FABRIC_DIR/scripts/set_env.sh" Detran peer0 >/dev/null
		local orderer_port orderer_name orderer_ca b
		orderer_port="$(jq -r '.orderers[0].port' "$CONTEXT_FILE")"
		orderer_name="$(jq -r '.orderers[0].name' "$CONTEXT_FILE")"
		orderer_ca="$NETWORK_DIR/organizations/ordererOrganizations/${DOMAIN}/orderers/${orderer_name}.${DOMAIN}/tls/ca.crt"
		for ((b = $1; b < $2; b++)); do
			peer channel fetch "$b" "$3/$b.pb" -c detran-channel -o "localhost:$orderer_port" \
				--ordererTLSHostnameOverride "$orderer_name.$DOMAIN" --tls --cafile "$orderer_ca" >/dev/null 2>&1
		done
	)
}

# Uso: dump_indy <de> <ate> <arquivo>: input de todas as transacoes e dados e
# topicos de todos os eventos dos blocos [de, ate], em hex minusculo
dump_indy() {
	local b
	: >"$3"
	for ((b = $1; b <= $2; b++)); do
		cast block "$b" --full --json --rpc-url "$INDY_RPC" | jq -r '.transactions[].input' >>"$3"
	done
	cast rpc eth_getLogs "{\"fromBlock\":\"$(printf '0x%x' "$1")\",\"toBlock\":\"$(printf '0x%x' "$2")\"}" \
		--rpc-url "$INDY_RPC" | jq -r '.[] | .data, .topics[]' >>"$3"
	tr 'A-F' 'a-f' <"$3" >"$3.tmp" && mv "$3.tmp" "$3"
}

# Uso: audita <descricao> <texto> <no Fabric: sim|nao> <na indy_besu: sim|nao>
audita() {
	local hex fab indy
	hex="$(printf '%s' "$2" | xxd -p | tr -d '\n')"
	fab=nao
	grep -rqaF -- "$2" "$AUDITORIA/fabric" && fab=sim
	indy=nao
	grep -qF -- "$hex" "$AUDITORIA/indy.txt" && indy=sim
	confere "$1 no Fabric" "$fab" "$3"
	confere "$1 na indy_besu" "$indy" "$4"
}

# encerra o teste com o resumo das falhas
fim_do_teste() {
	if ((FALHAS > 0)); then
		errorln "$FALHAS verificacao(oes) falharam"
		exit 1
	fi
	successln "$1"
}
