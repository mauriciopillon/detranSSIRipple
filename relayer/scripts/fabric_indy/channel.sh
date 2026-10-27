#!/usr/bin/env bash
# Abre o channel ICS-04 Fabric<->Indy-Besu 

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/env.sh"

infoln "Abrindo channel ICS-04..."
retry 5 "${RLY[@]}" tx channel "$PATH_NAME"
successln "Channel aberto."
