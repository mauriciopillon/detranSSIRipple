#!/usr/bin/env bash
# Gancho do entrypoint comum, sob o run.lock: confere os pedidos pagos no ledger
# e gera as rodadas.
set -euo pipefail
: "${RESULTADOS:?}"
[[ -f .runtime/pares.json ]] || { echo "Prepare os pedidos com make up caliper-emissao." >&2; exit 1; }
node scripts/pagar-pedidos.js --conferir
node ../comum/scripts/preparar-rodadas.js pago 'RegistrarPagamento -> CRLV emitida (ack) -> ConcluirTransferencia -> CONCLUIDO' \
  filaTimeoutMs ackTimeoutMs consultaAckMs
cp .runtime/test-params.json "$RESULTADOS/test-params.json"
