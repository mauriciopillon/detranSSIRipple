#!/usr/bin/env bash
# Configura o relayer do pagamento: home, chains Fabric e XRPLEVM, chave do
# relayer na XRPLEVM (com saldo para as taxas) e path fabric-events.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/env.sh"

infoln "Configurando relayer (home: $RLY_HOME)..."
detail "Limpando configuracao anterior..."
rm -rf "$RLY_HOME"
detail "Inicializando configuracao..."
"${RLY[@]}" config init
detail "Registrando chains ($CHAINS_DIR)..."
add_pair_chains "$CHAINS_DIR" "$FABRIC_CHAIN_ID" "$XRPLEVM_CONFIG"

# a conta do relayer e a do modulo XRPLEVM (mesmos bytes do endereco ethm1)
mnemonico="$(jq -r --arg c "$RELAYER_CONTA" '.accounts[] | select(.name == $c) | .mnemonic' \
	"$XRPLEVM_MODULE/config/relayer-accounts.json")"
destino="$(jq -r --arg c "$RELAYER_CONTA" '.accounts[] | select(.name == $c) | .cosmos_address' \
	"$XRPLEVM_MODULE/config/relayer-accounts.json")"
"${RLY[@]}" tendermint keys restore "$XRPLEVM_CHAIN_ID" "$RELAYER_KEY" "$mnemonico" >/dev/null
detail "Chave $RELAYER_KEY do relayer na XRPLEVM: $destino"

saldo() {
	exrpd query bank balances "$destino" --output json |
		jq -r '[.balances[] | select(.denom == "axrp") | .amount][0] // "0"'
}
if [[ "$(saldo)" == "0" ]]; then
	detail "Financiando o relayer com $RELAYER_SALDO (da alice)..."
	exrpd tx bank send alice "$destino" "$RELAYER_SALDO" --from alice --chain-id "$XRPLEVM_CHAIN_ID" \
		--keyring-backend test --gas auto --gas-adjustment 1.5 --gas-prices 1axrp --output json -y >/dev/null
	for _ in $(seq 1 20); do
		[[ "$(saldo)" != "0" ]] && break
		sleep 2
	done
	if [[ "$(saldo)" == "0" ]]; then
		errorln "O relayer continua sem saldo na XRPLEVM ($destino)"
		exit 1
	fi
fi
detail "Saldo do relayer: $(saldo) axrp"
successln "Relayer configurado."

infoln "Registrando path..."
detail "Path: $XRPLEVM_CHAIN_ID -> $FABRIC_CHAIN_ID"
detail "Nome: $PATH_NAME"
"${RLY[@]}" paths add "$XRPLEVM_CHAIN_ID" "$FABRIC_CHAIN_ID" "$PATH_NAME" --file="$PATH_FILE"
successln "Path registrado."
