#!/usr/bin/env bash
# Volta o fabric-events ao padrao da rede, so o cc_transferencia.
set -euo pipefail
bash "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/scripts/autorizar-pagamento.sh" restaurar
