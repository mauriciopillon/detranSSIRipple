#!/usr/bin/env bash
# Recria o home do relayer do par e registra as chains e o path.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/env.sh"

infoln "Configurando relayer (home: $RLY_HOME)..."

detail "Limpando configuracao anterior..."
rm -rf "$RLY_HOME"

detail "Inicializando configuracao..."
"${RLY[@]}" config init

detail "Registrando chains ($CHAINS_DIR)..."
add_pair_chains "$CHAINS_DIR" "$FABRIC_CHAIN_ID" "$BESU_CHAIN_ID"

successln "Relayer configurado."

infoln "Registrando path..."
detail "Path: $FABRIC_CHAIN_ID <-> $BESU_CHAIN_ID"
detail "Nome: $PATH_NAME"

"${RLY[@]}" paths add \
	"$FABRIC_CHAIN_ID" \
	"$BESU_CHAIN_ID" \
	"$PATH_NAME" \
	--file="$PATH_FILE"

successln "Path registrado."
