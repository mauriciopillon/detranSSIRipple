#!/usr/bin/env bash
# Entrada dos containers da indy_besu.
#   init: gera genesis, chaves dos validadores e static-nodes no volume da rede
#   no:   sobe o validador NO_INDICE com a chave dele

set -euo pipefail

# ==============================================================================
# Configuração
# ==============================================================================

NETWORK_NAME="${NETWORK_NAME:-indy_besu}"

# volume compartilhado com genesis, chaves e static-nodes
REDE_DIR="${REDE_DIR:-/opt/besu/rede}"
REDE_HOME="$REDE_DIR/$NETWORK_NAME"

RPC_BIND_HOST="${RPC_BIND_HOST:-127.0.0.1}"

# ==============================================================================
# Inicialização da chain
# ==============================================================================

iniciar_rede() {
	# bootstrap somente quando o volume ainda nao possui genesis
	if [[ -f "$REDE_HOME/networkFiles/genesis.json" ]]; then
		echo "Chain $NETWORK_NAME ja inicializada em $REDE_HOME. Reutilizando."
		exit 0
	fi
	HOME_DIR="$REDE_HOME" exec /opt/besu/init_chain.sh
}

# ==============================================================================
# Inicialização do node
# ==============================================================================

iniciar_no() {
	local indice="${NO_INDICE:?NO_INDICE precisa ser definido}"
	local data_dir="/opt/besu/no/data"

	# estado do no fica no container: o restart reaproveita, o down zera
	if [[ ! -f "$data_dir/key" ]]; then
		mkdir -p "$data_dir"
		cp "$REDE_HOME/nos/$indice/key" "$REDE_HOME/nos/$indice/key.pub" "$data_dir/"
	fi

	# os pares sao achados pelo nome do servico no compose (DNS)
	exec besu \
		--data-path="$data_dir" \
		--genesis-file="$REDE_HOME/networkFiles/genesis.json" \
		--static-nodes-file="$REDE_HOME/static-nodes.json" \
		--discovery-enabled=false \
		--Xdns-enabled=true \
		--Xdns-update-enabled=true \
		--rpc-http-enabled \
		--rpc-http-host="$RPC_BIND_HOST" \
		--rpc-http-port=8545 \
		--rpc-http-api=ETH,NET,IBFT,QBFT,DEBUG \
		--rpc-http-cors-origins=all \
		--rpc-ws-enabled \
		--rpc-ws-host="$RPC_BIND_HOST" \
		--rpc-ws-port=8546 \
		--p2p-host=0.0.0.0 \
		--p2p-port=30303 \
		--host-allowlist=* \
		--min-gas-price=0 \
		--revert-reason-enabled \
		--metrics-enabled \
		--metrics-host=0.0.0.0 \
		--metrics-port=9545
}

case "${1:-no}" in
init) iniciar_rede ;;
no) iniciar_no ;;
*)
	echo "Uso: docker-entrypoint.sh init|no" >&2
	exit 1
	;;
esac
