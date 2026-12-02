#!/usr/bin/env bash
# Gancho do entrypoint comum: consultas exige um pedido existente.
set -euo pipefail
if [[ "${CALIPER_BENCH:-}" == consultas && -z "${PEDIDO_ID:-}" ]]; then
  echo "Informe PEDIDO_ID de um pedido existente para o benchmark consultas." >&2
  exit 1
fi
