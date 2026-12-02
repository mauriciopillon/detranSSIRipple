#!/usr/bin/env bash
# Gancho do entrypoint comum, sob o run.lock: confere os pares e gera as rodadas.
set -euo pipefail
: "${RESULTADOS:?}"
[[ -f .runtime/pares.json ]] || { echo "Prepare os pares com make up caliper-authnz." >&2; exit 1; }
node ../comum/scripts/preparar-rodadas.js livre 'Provas das carteiras -> SolicitarTransferencia -> AGUARDANDO_PAGAMENTO'
cp .runtime/test-params.json "$RESULTADOS/test-params.json"
