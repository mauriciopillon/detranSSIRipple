#!/usr/bin/env bash
# Uso, na raiz do Detran: bash caliper/pagamento/scripts/executar.sh [build|smoke|consultas|preparar|pagamento]
# O build e explicito; executar nao faz deploy nem reinicia o ambiente.
set -euo pipefail

CENARIO="${1:-smoke}"
case "$CENARIO" in
  build|smoke|consultas|preparar|pagamento) ;;
  *) echo "Use build, smoke, consultas, preparar ou pagamento." >&2; exit 1 ;;
esac
if [[ "$CENARIO" == consultas && -z "${PEDIDO_ID:-}" ]]; then
  echo "Use PEDIDO_ID=TRF-... bash caliper/pagamento/scripts/executar.sh consultas." >&2
  exit 1
fi

PROJETO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
export PROJETO
export CALIPER_UID="$(id -u)" CALIPER_GID="$(id -g)"
mkdir -p "$PROJETO/caliper/pagamento/results" "$PROJETO/caliper/pagamento/.runtime"
if [[ "$CENARIO" == build ]]; then
  exec docker compose -f "$PROJETO/caliper/pagamento/docker/docker-compose.yml" build caliper
fi
if [[ "$CENARIO" == pagamento && -z "${FABRIC_CHANNEL:-}" ]]; then
  RLY_BINARY="${RLY_BINARY:-$PROJETO/relayer/build/yrly}"
  RLY_HOME="${RLY_HOME:-$PROJETO/relayer/home/xrpl_fabric}"
  PATH_NAME="${PATH_NAME:-xrplevm-a-fabric-pagamento}"
  FABRIC_CHANNEL=$("$RLY_BINARY" --home "$RLY_HOME" paths list --json | \
    jq -er --arg path "$PATH_NAME" '.[$path] |
      select(.src["chain-id"] == "xrplevm_1450001-1" and .dst["chain-id"] == "fabric_detran"
        and .src["port-id"] == "fabric-events" and .dst["port-id"] == "fabric-events") |
      .dst["channel-id"] | select(test("^channel-[0-9]+$"))')
  export FABRIC_CHANNEL
fi
if [[ "$CENARIO" != preparar ]]; then
  export CALIPER_CENARIO="$CENARIO"
  exec python3 "$PROJETO/caliper/pagamento/scripts/monitorar-recursos.py" \
    docker compose -f "$PROJETO/caliper/pagamento/docker/docker-compose.yml" \
    run --rm caliper "$CENARIO"
fi
exec docker compose -f "$PROJETO/caliper/pagamento/docker/docker-compose.yml" \
  run --rm caliper "$CENARIO"
