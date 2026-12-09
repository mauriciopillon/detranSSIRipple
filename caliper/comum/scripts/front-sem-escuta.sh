#!/usr/bin/env bash
# A escuta do front registraria os pagamentos e concluiria os pedidos do
# benchmark (emissao e fluxo): o front no ar e recriado sem a escuta
# (FRONT_ESCUTA=desligada) e o dashboard continua disponivel. Fica assim ate o
# proximo make up-front.
set -euo pipefail
PROJETO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
docker ps --format '{{.Names}}' | grep -qx detran_frontend || exit 0
if docker inspect -f '{{range .Config.Env}}{{println .}}{{end}}' detran_frontend | grep -qx 'FRONT_ESCUTA=desligada'; then
  exit 0
fi
echo "Recriando o front sem a escuta dos acks durante o cenario; religue com make up-front."
make --no-print-directory -C "$PROJETO" up-front FRONT_ESCUTA=desligada >/dev/null
