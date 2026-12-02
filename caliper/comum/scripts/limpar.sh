#!/usr/bin/env bash
# Uso: limpar.sh <cenario>. Remove somente configuracoes recriadas pelo executor.
set -euo pipefail
CENARIO="${1:?Informe o cenario}"
[[ "$CENARIO" =~ ^[a-z][a-z0-9-]*$ ]] || { echo "Cenario invalido." >&2; exit 1; }
WORKSPACE="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../$CENARIO" && pwd)"
RUNTIME="$WORKSPACE/.runtime"
mkdir -p "$RUNTIME"
if ! mkdir "$RUNTIME/run.lock"; then
  echo "Limpeza bloqueada: run.lock existe. Confira se ha execucao ativa ou lock residual." >&2
  exit 1
fi
trap 'rmdir "$RUNTIME/run.lock"' EXIT
rm -f -- "$RUNTIME/fabric.json" "$RUNTIME/$CENARIO.json" "$RUNTIME/test-params.json"
rm -f -- "$RUNTIME"/vazao-*-worker-*.json
echo "Configuracoes geradas removidas. Contas, reservas inflight e resultados preservados."
