#!/usr/bin/env bash
# Handshake IBC completo Fabric<->Indy-Besu:
#   init.sh -> clients.sh -> connection.sh -> channel.sh

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"

"$SCRIPT_DIR/init.sh"
"$SCRIPT_DIR/clients.sh"
"$SCRIPT_DIR/connection.sh"
"$SCRIPT_DIR/channel.sh"
