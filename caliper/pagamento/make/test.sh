#!/usr/bin/env bash
# O cc_ibc so envia direto durante a rodada; a saida sempre restaura.
set -euo pipefail
CALIPER="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
PROJETO="$(cd "$CALIPER/.." && pwd)"
if [[ -z "${FABRIC_CHANNEL:-}" ]]; then
  RLY_BINARY="${RLY_BINARY:-$PROJETO/relayer/build/yrly}"
  RLY_HOME="${RLY_HOME:-$PROJETO/relayer/home/xrpl_fabric}"
  PATH_NAME="${PATH_NAME:-xrplevm-a-fabric-pagamento}"
  FABRIC_CHANNEL=$("$RLY_BINARY" --home "$RLY_HOME" paths list --json | \
    jq -er --arg path "$PATH_NAME" '.[$path] |
      select(.src["chain-id"] == "xrplevm_1450001-1" and .dst["chain-id"] == "fabric_detran"
        and .src["port-id"] == "fabric-events" and .dst["port-id"] == "fabric-events") |
      .dst["channel-id"] | select(test("^channel-[0-9]+$"))')
fi
export FABRIC_CHANNEL
trap 'bash "$CALIPER/pagamento/scripts/autorizar-pagamento.sh" restaurar' EXIT
bash "$CALIPER/pagamento/scripts/autorizar-pagamento.sh" liberar
bash "$CALIPER/comum/scripts/executar.sh" pagamento rodar "${BENCH:-pagamento}"
