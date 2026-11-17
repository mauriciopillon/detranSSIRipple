#!/usr/bin/env bash
# Handshake IBC XRPLEVM (xrplevm-a) <-> Fabric na porta fabric-events (pagamento):
#   init.sh -> clients.sh -> connection.sh -> channel.sh
# A porta fabric-events do cc_ibc ja deve estar ligada (BindPortaMensagens) e,
# depois do channel, o client do Fabric precisa ser autorizado na XRPLEVM
# (xrplevm/scripts/autorizar_client_fabric.sh).
# Uso: ./handshake.sh   (make up-xrplevm, up-fabric e gen-fabric-config)

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"

"$SCRIPT_DIR/init.sh"
"$SCRIPT_DIR/clients.sh"
"$SCRIPT_DIR/connection.sh"
"$SCRIPT_DIR/channel.sh"
