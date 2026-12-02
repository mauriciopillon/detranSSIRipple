#!/usr/bin/env bash
# Configuracao explicita, fora da medicao. Preserva cc_transferencia por padrao.
set -euo pipefail
PROJETO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
cd "$PROJETO"
REMETENTES="${REMETENTES:-cc_transferencia,cc_ibc}"
PAYLOAD=$(jq -cn --arg remetentes "$REMETENTES" \
  '{function:"BindPortaMensagens",Args:["fabric-events",$remetentes]}')
bash fabric/identidades/invocar.sh svc-detran cc_ibc "$PAYLOAD"
