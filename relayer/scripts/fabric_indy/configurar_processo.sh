#!/usr/bin/env bash
# Configura o processo de transferencia no cc_transferencia (Configurar): porta
# e channel do path com o DetranVerifier, DID do Detran (dos artefatos
# publicados), conta e taxa do Detran e prazos. Feito na subida do ambiente,
# antes do front; o front so le a config.
# Uso (depois de make channel-detran e make detran-artefatos):
#   ./configurar_processo.sh
# Os valores podem ser trocados por variaveis de ambiente (ver abaixo).

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/env.sh"

PROJETO="$(cd "$SCRIPT_DIR/../../.." && pwd)"
INVOCAR="$PROJETO/fabric/identidades/invocar.sh"
ARTEFATOS="${ARTEFATOS:-$PROJETO/credenciais/dados/detran.json}"

DETRAN_PATH_NAME="${DETRAN_PATH_NAME:-fabric_detran-indy_besu-detran}"
PORTA="${PORTA:-detran}"
CONTA_XRPL_DETRAN="${CONTA_XRPL_DETRAN:-rDetranTaxa}"
TAXA_DETRAN="${TAXA_DETRAN:-1000000}"
TIMEOUT_PACOTE_SEG="${TIMEOUT_PACOTE_SEG:-600}"
PRAZO_PAGAMENTO_SEG="${PRAZO_PAGAMENTO_SEG:-86400}"

CANAL="$("${RLY[@]}" paths list --json 2>/dev/null | jq -r --arg p "$DETRAN_PATH_NAME" '.[$p].src["channel-id"] // empty')"
if [[ -z "$CANAL" ]]; then
	errorln "Path $DETRAN_PATH_NAME sem channel no home do relayer: rode make channel-detran"
	exit 1
fi
if [[ ! -f "$ARTEFATOS" ]]; then
	errorln "Artefatos do Detran nao encontrados em $ARTEFATOS: rode make detran-artefatos"
	exit 1
fi
DID_DETRAN="$(jq -r .did "$ARTEFATOS")"

CONFIG="$(jq -cn --arg porta "$PORTA" --arg canal "$CANAL" --arg did "$DID_DETRAN" \
	--arg conta "$CONTA_XRPL_DETRAN" --arg taxa "$TAXA_DETRAN" \
	--argjson timeout "$TIMEOUT_PACOTE_SEG" --argjson prazo "$PRAZO_PAGAMENTO_SEG" '{
	portaIBC: $porta, canalIndy: $canal, didDetran: $did, contaXRPLDetran: $conta,
	taxaDetran: $taxa, timeoutPacoteSeg: $timeout, prazoPagamentoSeg: $prazo}')"

infoln "Configurando o processo (porta $PORTA, channel $CANAL, Detran $DID_DETRAN)..."
FABRIC_LOGGING_SPEC=ERROR "$INVOCAR" svc-detran cc_transferencia \
	"$(jq -cn --arg c "$CONFIG" '{function: "Configurar", Args: [$c]}')" >/dev/null
"$INVOCAR" svc-detran cc_transferencia '{"function":"ConsultarConfig","Args":[]}' query 2>/dev/null | jq .
successln "Processo configurado."
