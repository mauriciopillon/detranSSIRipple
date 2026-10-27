#!/usr/bin/env bash
# Variaveis comuns aos scripts do par Fabric<->Indy-Besu

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/../utils.sh"

RLY_BINARY="${RLY_BINARY:-$SCRIPT_DIR/../../build/yrly}"
RLY_HOME="${RLY_HOME:-$SCRIPT_DIR/../../home/fabric_indy}"

CHAINS_DIR="${CHAINS_DIR:-$SCRIPT_DIR/../../configs/chains}"

FABRIC_ARTIFACTS="${FABRIC_ARTIFACTS:-$(cd "$SCRIPT_DIR/../../.." && pwd)/fabric/artifacts}"
PATH_FILE="${PATH_FILE:-$SCRIPT_DIR/../../configs/path/fabric_detran_indy_path.json}"

FABRIC_CHAIN_ID="${FABRIC_CHAIN_ID:-fabric_detran}"
INDY_CHAIN_ID="${INDY_CHAIN_ID:-indy_besu}"
PATH_NAME="${PATH_NAME:-fabric_detran-indy_besu}"

RLY=("$RLY_BINARY" --home "$RLY_HOME")

if [[ ! -x "$RLY_BINARY" ]]; then
	errorln "Binario yrly nao encontrado/executavel em: $RLY_BINARY (make build-relayer)"
	exit 1
fi
