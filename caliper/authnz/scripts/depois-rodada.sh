#!/usr/bin/env bash
# Gancho do entrypoint comum: marca os pares usados e resume a rodada.
set -euo pipefail
node -e "require('../comum/src/lib/pares').consolidar('.')"
node ../comum/scripts/resumir.js total_ms pedidos_ms provas_ms verificar_ms endosso_ms commit_ms
