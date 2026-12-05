#!/usr/bin/env bash
# Gancho do entrypoint comum: marca os pares usados e resume a rodada.
set -euo pipefail
node -e "require('../comum/src/lib/pares').consolidar('.')"
node ../comum/scripts/resumir.js total_ms sistema_ms provas_ms verificar_ms solicitar_ms vp_ms fila_pagamento_ms enviar_ms \
  ack_pagamento_ms fila_emissao_ms registrar_ms emissao_ms concluir_ms
