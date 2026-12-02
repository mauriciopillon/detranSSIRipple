#!/usr/bin/env bash
# Variaveis do par Fabric <-> XRPLEVM (pagamento). Home proprio, separado do
# fabric_indy: o checkpoint do relayer e por chain e seria dividido entre os paths.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/../utils.sh"

PROJETO="$(cd "$SCRIPT_DIR/../../.." && pwd)"
RLY_BINARY="${RLY_BINARY:-$PROJETO/relayer/build/yrly}"
RLY_HOME="${RLY_HOME:-$PROJETO/relayer/home/xrpl_fabric}"
CHAINS_DIR="${CHAINS_DIR:-$PROJETO/relayer/configs/chains}"
FABRIC_ARTIFACTS="${FABRIC_ARTIFACTS:-$PROJETO/fabric/artifacts}"
PATH_FILE="${PATH_FILE:-$PROJETO/relayer/configs/path/xrplevm_fabric_pagamento_path.json}"

XRPLEVM_CHAIN_ID="${XRPLEVM_CHAIN_ID:-xrplevm_1450001-1}"
# RPC EVM do observador (na baia, a maquina da XRPLEVM): saldo do relayer
XRPLEVM_RPC="${XRPLEVM_RPC:-http://127.0.0.1:8545}"
# config da chain em $CHAINS_DIR (o chain-id vem de dentro do arquivo)
XRPLEVM_CONFIG="${XRPLEVM_CONFIG:-xrplevm}"
FABRIC_CHAIN_ID="${FABRIC_CHAIN_ID:-fabric_detran}"
PATH_NAME="${PATH_NAME:-xrplevm-a-fabric-pagamento}"

# Contas do modulo XRPLEVM; topologia e observador definidos pelo DETRAN.
XRPLEVM_MODULE="${XRPLEVM_MODULE:-$PROJETO/src_codes/xrplevm-module}"
XRPLEVM_SERVICO="${XRPLEVM_SERVICO:-xrplevm-a}"
XRPLEVM_COMPOSE_FILE="${XRPLEVM_COMPOSE_FILE:-$PROJETO/xrplevm/docker/docker-compose.yml}"
RELAYER_CONTA="${RELAYER_CONTA:-relayer-xrplevm-a}"
RELAYER_KEY="${RELAYER_KEY:-relayer}"
# saldo do relayer na XRPLEVM (taxas das transacoes IBC): 1000 XRP
RELAYER_SALDO="${RELAYER_SALDO:-1000000000000000000000axrp}"

RLY=("$RLY_BINARY" --home "$RLY_HOME")

# RLY_OPCIONAL=1: script que so usa o exrpd (autorizacao na maquina da XRPLEVM)
if [[ ! -x "$RLY_BINARY" && "${RLY_OPCIONAL:-0}" != 1 ]]; then
	errorln "Binario yrly nao encontrado/executavel em: $RLY_BINARY (make build-relayer)"
	exit 1
fi

# exrpd dentro do container da xrplevm-a (chaves de teste no keyring test)
exrpd() {
	docker compose -f "$XRPLEVM_COMPOSE_FILE" exec -T "$XRPLEVM_SERVICO" \
		/app/bin/exrpd "$@" --home /app/.exrpd --node tcp://localhost:26657
}

# Governanca assinada pelas contas dos quatro validadores, em seus proprios homes.
exrpd_validador() {
	local indice="$1"
	shift
	[[ "$indice" =~ ^[0-3]$ ]] || { errorln "Indice de validador invalido"; return 1; }
	docker compose -f "$XRPLEVM_COMPOSE_FILE" exec -T "xrplevm-a-validador-$indice" \
		/app/bin/exrpd "$@" --home /app/.exrpd --node tcp://localhost:26657
}
