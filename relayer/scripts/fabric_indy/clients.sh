#!/usr/bin/env bash
# Cria os clients IBC nas duas chains: hb-qbft no cc_ibc (Fabric verifica a
# Indy-Besu) e fabric-msp no IBCHandler (Indy-Besu verifica o Fabric).

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/env.sh"

infoln "Criando clients IBC..."
retry 5 "${RLY[@]}" tx clients "$PATH_NAME"
successln "Clients criados."
