#!/usr/bin/env bash
# Container temporario: pagamento escreve somente no cc_ibc e movimenta XRP.
# Nao sobe chains e nao cria pedidos de transferencia ou veiculos.
set -euo pipefail

CENARIO="${1:-smoke}"
case "$CENARIO" in
  smoke|consultas|pagamento) ;;
  preparar) exec node /opt/caliper/scripts/preparar-contas.js ;;
  *) echo "Use smoke, consultas, preparar ou pagamento." >&2; exit 1 ;;
esac
if [[ "$CENARIO" == consultas && -z "${PEDIDO_ID:-}" ]]; then
  echo "Informe PEDIDO_ID de um pedido existente para o cenario consultas." >&2
  exit 1
fi
if [[ "$CENARIO" == pagamento ]]; then
  : "${FABRIC_CHANNEL:?Informe o canal IBC do lado Fabric}"
  if [[ ! -f /opt/caliper/.runtime/payment-accounts.json ]]; then
    echo "Prepare e financie as contas antes de executar pagamento." >&2
    exit 1
  fi
fi

if ! mkdir /opt/caliper/.runtime/run.lock; then
  echo "Outra execucao pode estar ativa. Verifique run.lock antes de tentar novamente." >&2
  exit 1
fi
trap 'rmdir /opt/caliper/.runtime/run.lock' EXIT
export CALIPER_CENARIO="$CENARIO"
export CALIPER_RUN_ID="${CALIPER_RUN_ID:-$(node -p "require('crypto').randomUUID()")}"

export CALIPER_RESULTS_SUBDIR="${CALIPER_RESULTS_SUBDIR:-$(node -p "require('/opt/caliper/src/lib/resultados').nomeRodada()")}"
RESULTADOS="$(node -p "require('/opt/caliper/src/lib/resultados').pastaResultados('/opt/caliper')")"
mkdir -p "$RESULTADOS"

BENCHCONFIG="src/benchmarks/$CENARIO.yaml"
if [[ "$CENARIO" == pagamento ]]; then
  node /opt/caliper/scripts/preparar-benchmark.js
  # Copia o snapshot usado pelos workers, antes da recuperacao e da rodada.
  cp /opt/caliper/.runtime/test-params.json "$RESULTADOS/test-params.json"
  BENCHCONFIG=".runtime/pagamento.json"
fi
node /opt/caliper/scripts/preparar-rede.js
if [[ "$CENARIO" == pagamento ]]; then
  node /opt/caliper/scripts/recuperar-contas.js
fi
# Relatorios e qualquer log do processo ficam no volume de resultados.
cd "$RESULTADOS"
RELATORIO="$RESULTADOS/${CENARIO}-$CALIPER_RUN_ID.html"
CODIGO=0
/opt/caliper/node_modules/.bin/caliper launch manager \
  --caliper-workspace /opt/caliper \
  --caliper-networkconfig .runtime/fabric.json \
  --caliper-benchconfig "$BENCHCONFIG" \
  --caliper-report-path "$RELATORIO" \
  --caliper-flow-skip-install || CODIGO=$?
if [[ "$CENARIO" == pagamento ]]; then
  node /opt/caliper/scripts/resumir-pagamento.js
fi
exit "$CODIGO"
