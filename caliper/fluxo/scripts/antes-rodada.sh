#!/usr/bin/env bash
# Gancho do entrypoint comum, sob o run.lock: confere os pares e gera as rodadas.
set -euo pipefail
: "${RESULTADOS:?}"
[[ -f .runtime/pares.json ]] || { echo "Prepare os pares com make up caliper-fluxo." >&2; exit 1; }
node ../comum/scripts/preparar-rodadas.js livre \
  'AuthN/Z -> EnviarPagamento -> ack da XRPLEVM -> RegistrarPagamento -> CRLV emitida -> CONCLUIDO' \
  filaTimeoutMs ackTimeoutMs consultaAckMs
cp .runtime/test-params.json "$RESULTADOS/test-params.json"
