#!/usr/bin/env bash
# Configura o processo de transferencia no cc_transferencia (Configurar): DID do
# Detran (dos artefatos publicados), conta e taxa do Detran e prazo de
# pagamento. Feito na subida do ambiente, antes do front.
# Uso (depois de make up-fabric e make detran-artefatos):
#   ./configurar_processo.sh
# Os valores podem ser trocados por variaveis de ambiente (ver abaixo).

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJETO="$(cd "$SCRIPT_DIR/../.." && pwd)"
source "$PROJETO/relayer/scripts/utils.sh"

INVOCAR="$SCRIPT_DIR/invocar.sh"
ARTEFATOS="${ARTEFATOS:-$PROJETO/credenciais/dados/detran.json}"

CONTA_XRPL_DETRAN="${CONTA_XRPL_DETRAN:-rDetranTaxa}"
TAXA_DETRAN="${TAXA_DETRAN:-1000000}"
PRAZO_PAGAMENTO_SEG="${PRAZO_PAGAMENTO_SEG:-86400}"

if [[ ! -f "$ARTEFATOS" ]]; then
	errorln "Artefatos do Detran nao encontrados em $ARTEFATOS: rode make detran-artefatos"
	exit 1
fi
DID_DETRAN="$(jq -r .did "$ARTEFATOS")"

CONFIG="$(jq -cn --arg did "$DID_DETRAN" --arg conta "$CONTA_XRPL_DETRAN" --arg taxa "$TAXA_DETRAN" \
	--argjson prazo "$PRAZO_PAGAMENTO_SEG" '{
	didDetran: $did, contaXRPLDetran: $conta, taxaDetran: $taxa, prazoPagamentoSeg: $prazo}')"

infoln "Configurando o processo (Detran $DID_DETRAN)..."
FABRIC_LOGGING_SPEC=ERROR "$INVOCAR" svc-detran cc_transferencia \
	"$(jq -cn --arg c "$CONFIG" '{function: "Configurar", Args: [$c]}')" >/dev/null
"$INVOCAR" svc-detran cc_transferencia '{"function":"ConsultarConfig","Args":[]}' query 2>/dev/null | jq .
successln "Processo configurado."
