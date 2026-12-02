#!/usr/bin/env bash
# Container temporario de uma rodada: entrypoint.sh <cenario> <benchmark>.
# O workspace do Caliper e /opt/caliper/<cenario>; nao sobe chains nem faz deploy.
# Ganchos opcionais do cenario, dentro do container e sob o run.lock:
#   <cenario>/scripts/antes-rodada.sh   depois do fabric.json, antes da medicao
#   <cenario>/scripts/depois-rodada.sh  depois do caliper launch, mesmo com falha
set -euo pipefail

CENARIO="${1:?Informe o cenario}"
BENCH="${2:-$CENARIO}"
[[ "$CENARIO" =~ ^[a-z][a-z0-9-]*$ && "$BENCH" =~ ^[a-z][a-z0-9-]*$ ]] || {
  echo "Cenario ou benchmark invalido." >&2; exit 1; }
COMUM=/opt/caliper/comum
WORKSPACE="/opt/caliper/$CENARIO"
[[ -d "$WORKSPACE/src" ]] || { echo "Cenario inexistente: $CENARIO." >&2; exit 1; }
cd "$WORKSPACE"

if ! mkdir .runtime/run.lock; then
  echo "Outra execucao pode estar ativa. Verifique run.lock antes de tentar novamente." >&2
  exit 1
fi
trap 'rmdir "$WORKSPACE/.runtime/run.lock"' EXIT
export CALIPER_CENARIO="$CENARIO" CALIPER_BENCH="$BENCH"
export CALIPER_RUN_ID="${CALIPER_RUN_ID:-$(node -p "require('crypto').randomUUID()")}"
export CALIPER_RESULTS_SUBDIR="${CALIPER_RESULTS_SUBDIR:-$(node -p "require('$COMUM/src/lib/resultados').nomeRodada()")}"
RESULTADOS="$(node -p "require('$COMUM/src/lib/resultados').pastaResultados('$WORKSPACE')")"
export RESULTADOS
mkdir -p "$RESULTADOS"

node "$COMUM/scripts/preparar-rede.js" "$WORKSPACE"
# Metricas ao vivo no Pushgateway da observabilidade, se estiver no ar; sem ele
# a rodada segue so com os relatorios.
if [[ -n "${CALIPER_PUSHGATEWAY:-}" ]]; then
  if node -e "fetch(process.argv[1] + '/-/ready', { signal: AbortSignal.timeout(2000) })
    .then((r) => process.exit(r.ok ? 0 : 1), () => process.exit(1))" "$CALIPER_PUSHGATEWAY"; then
    echo "Metricas ao vivo em $CALIPER_PUSHGATEWAY."
  else
    echo "Pushgateway fora do ar em $CALIPER_PUSHGATEWAY: rodada sem metricas ao vivo."
    unset CALIPER_PUSHGATEWAY
  fi
fi
# Benchmark fixo em src/benchmarks; o gerado pelo gancho fica em .runtime.
BENCHCONFIG="src/benchmarks/$BENCH.yaml"
[[ -f "$BENCHCONFIG" ]] || BENCHCONFIG=".runtime/$BENCH.json"
if [[ -f scripts/antes-rodada.sh ]]; then bash scripts/antes-rodada.sh; fi
[[ -f "$BENCHCONFIG" ]] || { echo "Benchmark inexistente: $BENCH." >&2; exit 1; }

# Relatorios e qualquer log do processo ficam no volume de resultados.
cd "$RESULTADOS"
CODIGO=0
/opt/caliper/node_modules/.bin/caliper launch manager \
  --caliper-workspace "$WORKSPACE" \
  --caliper-networkconfig .runtime/fabric.json \
  --caliper-benchconfig "$BENCHCONFIG" \
  --caliper-report-path "$RESULTADOS/${BENCH}-$CALIPER_RUN_ID.html" \
  --caliper-flow-skip-install || CODIGO=$?
cd "$WORKSPACE"
if [[ -f scripts/depois-rodada.sh ]] && ! bash scripts/depois-rodada.sh && [[ "$CODIGO" == 0 ]]; then
  CODIGO=1
fi
exit "$CODIGO"
