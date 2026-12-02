#!/usr/bin/env bash
# Gancho do entrypoint comum: marca os pedidos usados e resume a rodada.
set -euo pipefail
node -e "require('../comum/src/lib/pares').consolidar('.')"
node ../comum/scripts/resumir.js total_ms fila_emissao_ms registrar_ms emissao_ms concluir_ms
