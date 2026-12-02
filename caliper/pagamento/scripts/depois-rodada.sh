#!/usr/bin/env bash
# Gancho do entrypoint comum: resumo sanitizado da rodada.
set -euo pipefail
node scripts/resumir-pagamento.js
