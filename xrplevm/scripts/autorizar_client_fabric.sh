#!/usr/bin/env bash
# Autoriza o client do Fabric no modulo fabric-events da xrplevm-a por governanca
# Uso: ./autorizar_client_fabric.sh [client] 

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
# na baia o relayer fica na maquina do Fabric: a da XRPLEVM so usa o exrpd e
# recebe o client por argumento
RLY_OPCIONAL=1
source "$SCRIPT_DIR/../../relayer/scripts/xrpl_fabric/env.sh"

CLIENT_FABRIC="${1:-}"
if [[ -z "$CLIENT_FABRIC" && -x "$RLY_BINARY" ]]; then
	CLIENT_FABRIC="$("${RLY[@]}" paths list --json 2>/dev/null | jq -r --arg p "$PATH_NAME" '.[$p].src["client-id"] // empty')"
fi
if [[ -z "$CLIENT_FABRIC" ]]; then
	errorln "Client do Fabric na XRPLEVM nao encontrado no path $PATH_NAME: rode o handshake antes (ou informe o client)"
	exit 1
fi
EXECUTION_GAS_LIMIT="${EXECUTION_GAS_LIMIT:-1000000}"

tx() {
	exrpd tx "$@" --from alice --chain-id "$XRPLEVM_CHAIN_ID" --keyring-backend test \
		--gas 600000 --fees 20000000000000000axrp --output json -y
}

infoln "Autorizando o client $CLIENT_FABRIC no fabric-events da $XRPLEVM_CHAIN_ID..."
resultado="$(tx fabric-events update-config --allowed-client "$CLIENT_FABRIC" \
	--execution-gas-limit "$EXECUTION_GAS_LIMIT" --deposit 1axrp)"
if [[ "$(jq -r .code <<<"$resultado")" != "0" ]]; then
	errorln "Proposta recusada: $(jq -c . <<<"$resultado")"
	exit 1
fi
hash="$(jq -r .txhash <<<"$resultado")"

proposta=""
for _ in $(seq 1 30); do
	if recibo="$(exrpd query tx "$hash" --output json 2>/dev/null)"; then
		if [[ "$(jq -r .code <<<"$recibo")" != "0" ]]; then
			errorln "Proposta falhou: $(jq -r .raw_log <<<"$recibo")"
			exit 1
		fi
		proposta="$(jq -r '[.events[].attributes[] | select(.key == "proposal_id") | .value][0]' <<<"$recibo")"
		break
	fi
	sleep 1
done
if [[ -z "$proposta" || "$proposta" == "null" ]]; then
	errorln "Proposta da tx $hash nao encontrada"
	exit 1
fi
detail "Proposta $proposta: coletando votos dos quatro validadores"
for i in 0 1 2 3; do
	voto="$(exrpd_validador "$i" tx gov vote "$proposta" yes --from validator \
		--chain-id "$XRPLEVM_CHAIN_ID" --keyring-backend test --gas 600000 \
		--fees 20000000000000000axrp --output json -y)"
	if [[ "$(jq -r .code <<<"$voto")" != 0 ]]; then
		errorln "Voto do validador $i recusado na proposta $proposta"
		exit 1
	fi
done

for _ in $(seq 1 60); do
	status="$(exrpd query gov proposal "$proposta" --output json | jq -r .proposal.status)"
	case "$status" in
	PROPOSAL_STATUS_PASSED)
		successln "Client $CLIENT_FABRIC autorizado (proposta $proposta)."
		exrpd query fabric-events config --output json | jq -c .
		exit 0
		;;
	PROPOSAL_STATUS_REJECTED | PROPOSAL_STATUS_FAILED)
		errorln "Proposta $proposta: $status"
		exit 1
		;;
	esac
	sleep 1
done
errorln "Proposta $proposta sem resultado: confira antes de continuar"
exit 1
