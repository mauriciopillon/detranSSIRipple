#!/usr/bin/env bash
# Front parado durante as rodadas; o gancho antes-rodada confere os pedidos.
set -euo pipefail
CALIPER="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
bash "$CALIPER/comum/scripts/front-sem-escuta.sh"
bash "$CALIPER/comum/scripts/executar.sh" emissao rodar "${BENCH:-emissao}"
