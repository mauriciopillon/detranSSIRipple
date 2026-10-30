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

# espera o pacote sair de PENDENTE (o relayer em container entrega e traz o
# ack) e imprime o resultado do QueryAck
# Uso: esperar_ack <porta> <canal> <sequencia> [segundos]
esperar_ack() {
	local porta="$1" canal="$2" seq="$3" prazo="${4:-120}" res
	local fim=$((SECONDS + prazo))
	while true; do
		res="$(cc_query cc_ibc "{\"function\":\"QueryAck\",\"Args\":[\"$porta\",\"$canal\",\"$seq\"]}")"
		if [[ "$(jq -r .estado <<<"$res")" != "PENDENTE" ]] || ((SECONDS >= fim)); then
			echo "$res"
			return
		fi
		sleep 2
	done
}

# encerra o teste com o resumo das falhas
fim_do_teste() {
	if ((FALHAS > 0)); then
		errorln "$FALHAS verificacao(oes) falharam"
		exit 1
	fi
	successln "$1"
}
