#!/usr/bin/env bash
# Remetentes da porta fabric-events do cc_ibc, fora da medicao.
# liberar: cc_ibc envia o pagamento direto, so durante a rodada.
# restaurar: volta ao padrao da rede, so o cc_transferencia.
set -euo pipefail
PROJETO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
cd "$PROJETO"
case "${1:-liberar}" in
  liberar) REMETENTES="cc_transferencia,cc_ibc" ;;
  restaurar) REMETENTES="cc_transferencia" ;;
  *) echo "Use liberar ou restaurar." >&2; exit 1 ;;
esac
PAYLOAD=$(jq -cn --arg remetentes "$REMETENTES" \
  '{function:"BindPortaMensagens",Args:["fabric-events",$remetentes]}')
FABRIC_LOGGING_SPEC=ERROR bash fabric/identidades/invocar.sh svc-detran cc_ibc "$PAYLOAD"
