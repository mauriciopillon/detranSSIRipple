#!/usr/bin/env bash
# Inicializa uma chain Besu (QBFT) e inicia o node.

set -euo pipefail

# ==============================================================================
# Configuração
# ==============================================================================

NETWORK_NAME="${NETWORK_NAME:-besu_chain}"

# define onde os dados da chain serao armazenados dentro do container.
export HOME_DIR="${HOME_DIR:-/opt/besu/testdata/$NETWORK_NAME}"

RPC_BIND_HOST="${RPC_BIND_HOST:-127.0.0.1}"

# ==============================================================================
# Inicialização da chain
# ==============================================================================

# bootstrap da chain besu somente quando o volume ainda nao possui genesis.
if [[ ! -f "$HOME_DIR/networkFiles/genesis.json" ]]; then
	/opt/besu/init_chain.sh
else
	echo "Chain $NETWORK_NAME ja inicializada em $HOME_DIR. Reutilizando estado persistido."
fi

# ==============================================================================
# Inicialização do node
# ==============================================================================

exec besu \
	--data-path="$HOME_DIR/data" \
	--genesis-file="$HOME_DIR/networkFiles/genesis.json" \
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
	--revert-reason-enabled
