#!/usr/bin/env bash
# Contas exclusivas do benchmark e saldo na XRPLEVM, fora da medicao.
set -euo pipefail
CALIPER="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
bash "$CALIPER/comum/scripts/executar.sh" pagamento node scripts/preparar-contas.js
bash "$CALIPER/pagamento/scripts/financiar-contas.sh"
