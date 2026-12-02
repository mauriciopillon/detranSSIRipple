#!/usr/bin/env bash
# Um par vendedor/comprador livre por transacao das rodadas, fora da medicao.
set -euo pipefail
CALIPER="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
N=$(jq -er '.configs.rodadas | map(.tx) | add' "$CALIPER/authnz/test-params.json")
bash "$CALIPER/comum/scripts/preparar-pares.sh" authnz "$N"
