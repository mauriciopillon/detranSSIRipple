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
# mesmo saldo visto pela EVM (axrp = wei): consulta e envio pela RPC, que pode
# estar em outra maquina na baia (sem exrpd no container da XRPLEVM)
conta_evm="$(jq -r --arg c "$RELAYER_CONTA" '.accounts[] | select(.name == $c) | .evm_address' \
	"$XRPLEVM_MODULE/config/relayer-accounts.json")"
"${RLY[@]}" tendermint keys restore "$XRPLEVM_CHAIN_ID" "$RELAYER_KEY" "$mnemonico" >/dev/null
detail "Chave $RELAYER_KEY do relayer na XRPLEVM: $destino ($conta_evm)"

saldo() {
	cast balance "$conta_evm" --rpc-url "$XRPLEVM_RPC"
}
if [[ "$(saldo)" == "0" ]]; then
	detail "Financiando o relayer com $RELAYER_SALDO (da alice, pela RPC EVM $XRPLEVM_RPC)..."
	chave_alice="$(jq -r '.accounts[] | select(.name == "alice") | .private_key' "$XRPLEVM_MODULE/config/user-accounts.json")"
	cast send "$conta_evm" --value "${RELAYER_SALDO%axrp}" --private-key "$chave_alice" \
		--rpc-url "$XRPLEVM_RPC" --legacy >/dev/null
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
