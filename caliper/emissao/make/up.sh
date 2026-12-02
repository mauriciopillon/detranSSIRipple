#!/usr/bin/env bash
# Um pedido pago por transacao das rodadas, fora da medicao: pares novos so para
# o que falta e, para cada um, AuthN/Z e pagamento ate o ack success.
set -euo pipefail
CALIPER="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
EXECUTAR="$CALIPER/comum/scripts/executar.sh"
bash "$CALIPER/comum/scripts/front-sem-escuta.sh"
FALTAM="$(bash "$EXECUTAR" emissao node scripts/pagar-pedidos.js --faltam | tail -n 1)"
[[ "$FALTAM" =~ ^[0-9]+$ ]] || { echo "Nao foi possivel conferir os pedidos preparados." >&2; exit 1; }
if ((FALTAM > 0)); then
  bash "$CALIPER/comum/scripts/preparar-pares.sh" emissao "$FALTAM"
fi
bash "$EXECUTAR" emissao node scripts/pagar-pedidos.js
