#!/usr/bin/env bash
# Deploy do Multicall3 na indy_besu: o relayer junta o UpdateClient e os pacotes
# de um lote numa tx (multicall3_address em relayer/configs/chains/indy_besu.json).
# Conta so para isso (MULTICALL3_INDEX do mnemonico), na nonce 0: o endereco e
# sempre o mesmo e vai fixo no config do relayer. Se o contrato ja esta la, nada a fazer.
# O Multicall3 nao tem estado nem permissao: chamar por ele e igual a chamar o
# IBCHandler direto (o handler nao restringe quem manda as Msgs do relayer).
# Como usar:
#   NETWORK_NAME=indy_besu \
#   RPC_URL=http://127.0.0.1:8645 \
#   DEPLOYMENTS_DIR=indy-besu/deployments \
#   ./deploy_multicall3.sh

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/utils.sh"

NETWORK_NAME="${NETWORK_NAME:?NETWORK_NAME precisa ser definido}"
RPC_URL="${RPC_URL:?RPC_URL precisa ser definido}"
DEPLOYMENTS_DIR="${DEPLOYMENTS_DIR:?DEPLOYMENTS_DIR precisa ser definido (pasta deployments da rede)}"
MNEMONIC="${MNEMONIC:-candy maple cake sugar pudding cream honey rich smooth crumble sweet treat}"
MULTICALL3_INDEX="${MULTICALL3_INDEX:-20}"

APP_DIR="$SCRIPT_DIR/../multicall3"
OUT_FILE="$DEPLOYMENTS_DIR/$NETWORK_NAME.json"
CONFIG_RELAYER="$SCRIPT_DIR/../../relayer/configs/chains/$NETWORK_NAME.json"

FORGE_BIN="${FORGE_BIN:-forge}"
CAST_BIN="${CAST_BIN:-cast}"

conta="$("$CAST_BIN" wallet address --mnemonic "$MNEMONIC" --mnemonic-index "$MULTICALL3_INDEX")"
endereco="$("$CAST_BIN" compute-address "$conta" --nonce 0 | awk '{print $NF}')"

if [[ -f "$CONFIG_RELAYER" ]]; then
	no_config="$(jq -r '.chain.multicall3_address // ""' "$CONFIG_RELAYER")"
	if [[ "${no_config,,}" != "${endereco,,}" ]]; then
		errorln "multicall3_address em $CONFIG_RELAYER ($no_config) difere do endereco do deploy ($endereco)"
		exit 1
	fi
fi

if [[ "$("$CAST_BIN" code "$endereco" --rpc-url "$RPC_URL")" != "0x" ]]; then
	successln "Multicall3 ja esta em $endereco."
else
	nonce="$("$CAST_BIN" nonce "$conta" --rpc-url "$RPC_URL")"
	if [[ "$nonce" != 0 ]]; then
		errorln "A conta $conta (indice $MULTICALL3_INDEX) ja usou a nonce 0 sem criar o Multicall3 em $endereco"
		exit 1
	fi
	infoln "Deployando Multicall3 em $endereco (conta $conta)..."
	# gas de graca na indy_besu (min-gas-price=0): a conta nao precisa de saldo
	(
		cd "$APP_DIR"
		"$FORGE_BIN" create Multicall3 \
			--rpc-url "$RPC_URL" \
			--mnemonic "$MNEMONIC" \
			--mnemonic-index "$MULTICALL3_INDEX" \
			--legacy --gas-price 0 --broadcast
	)
	if [[ "$("$CAST_BIN" code "$endereco" --rpc-url "$RPC_URL")" == "0x" ]]; then
		errorln "Multicall3 nao apareceu em $endereco"
		exit 1
	fi
	successln "Multicall3 deployado em $endereco."
fi

if [[ -f "$OUT_FILE" ]]; then
	tmp="$(mktemp)"
	jq --arg a "$endereco" '.multicall3 = $a' "$OUT_FILE" >"$tmp" && mv "$tmp" "$OUT_FILE"
	successln "Endereco salvo em $OUT_FILE"
fi
