#!/usr/bin/env bash
# Gancho do entrypoint comum, sob o run.lock: congela os parametros, guarda o
# snapshot nos resultados e recupera reservas da rodada anterior.
set -euo pipefail
: "${FABRIC_CHANNEL:?Informe o canal IBC do lado Fabric}"
: "${RESULTADOS:?}"
if [[ ! -f .runtime/payment-accounts.json ]]; then
  echo "Prepare e financie as contas antes de executar pagamento." >&2
  exit 1
fi
node scripts/preparar-benchmark.js
cp .runtime/test-params.json "$RESULTADOS/test-params.json"
node scripts/recuperar-contas.js
