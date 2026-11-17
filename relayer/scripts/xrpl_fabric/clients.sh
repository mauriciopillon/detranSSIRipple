#!/usr/bin/env bash
# Cria os clients IBC do pagamento: fabric-msp na XRPLEVM e 07-tendermint no Fabric.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/env.sh"

# light client local da XRPLEVM (cabecalhos Tendermint verificados pelo relayer);
# sem ele o tx clients falha com "no headers exist"
infoln "Inicializando o light client da $XRPLEVM_CHAIN_ID..."
retry 5 "${RLY[@]}" tendermint light init "$XRPLEVM_CHAIN_ID" -f

infoln "Criando clients IBC..."
retry 5 "${RLY[@]}" tx clients "$PATH_NAME"
successln "Clients criados."
