#!/usr/bin/env bash
# Remove somente configuracoes recriadas pelo executor.
set -euo pipefail
WORKSPACE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
RUNTIME="$WORKSPACE/.runtime"
mkdir -p "$RUNTIME"
if ! mkdir "$RUNTIME/run.lock"; then
  echo "Limpeza bloqueada: run.lock existe. Confira se ha execucao ativa ou lock residual." >&2
  exit 1
fi
trap 'rmdir "$RUNTIME/run.lock"' EXIT
rm -f -- "$RUNTIME/fabric.json" "$RUNTIME/pagamento.json" "$RUNTIME/test-params.json"
rm -f -- "$RUNTIME"/vazao-*-worker-*.json
echo "Configuracoes geradas removidas. Contas, reservas inflight e resultados preservados."
