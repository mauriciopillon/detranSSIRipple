#!/usr/bin/env bash
# Uso, de qualquer pasta:
#   executar.sh build                       constroi a imagem unica do Caliper
#   executar.sh <cenario> rodar [benchmark] rodada medida (benchmark padrao = cenario)
#   executar.sh <cenario> node <script.js> [args]  preparacao no container, fora da medicao
# Nao faz deploy nem reinicia o ambiente.
set -euo pipefail
CALIPER="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
PROJETO="$(cd "$CALIPER/.." && pwd)"
COMPOSE="$CALIPER/docker/docker-compose.yml"
export PROJETO CALIPER_UID="$(id -u)" CALIPER_GID="$(id -g)"

if [[ "${1:-}" == build ]]; then
  CALIPER_CENARIO=build exec docker compose -f "$COMPOSE" build caliper
fi
CENARIO="${1:?Informe o cenario}"
ACAO="${2:?Informe rodar ou node}"
[[ "$CENARIO" =~ ^[a-z][a-z0-9-]*$ && "$CENARIO" != comum && -d "$CALIPER/$CENARIO/src" ]] || {
  echo "Cenario inexistente: $CENARIO." >&2; exit 1; }
export CALIPER_CENARIO="$CENARIO"
mkdir -p "$CALIPER/$CENARIO/results" "$CALIPER/$CENARIO/.runtime"
case "$ACAO" in
  rodar)
    exec python3 "$CALIPER/comum/scripts/monitorar-recursos.py" "$CALIPER/$CENARIO" "${3:-$CENARIO}" \
      docker compose -f "$COMPOSE" run --rm caliper "$CENARIO" "${3:-$CENARIO}" ;;
  node)
    exec docker compose -f "$COMPOSE" run --rm --entrypoint node caliper "/opt/caliper/$CENARIO/${3:?Informe o script}" "${@:4}" ;;
  *) echo "Use rodar ou node." >&2; exit 1 ;;
esac
