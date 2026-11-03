#!/usr/bin/env bash
# Configura o processo de transferencia no cc_transferencia: DID do
# Detran (dos artefatos publicados), conta e taxa do Detran, prazo de pagamento
# e URL do servico de credenciais que verifica as provas. Feito na subida do
# ambiente, antes do front.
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
# os chaincodes rodam em containers na rede do Fabric e alcancam o servico do
# host pelo gateway dessa rede  
REDE_FABRIC="${REDE_FABRIC:-DetranNetwork_net}"
PORTA_SERVICO="${PORTA_SERVICO:-8080}"

if [[ ! -f "$ARTEFATOS" ]]; then
	errorln "Artefatos do Detran nao encontrados em $ARTEFATOS: rode make detran-artefatos"
	exit 1
fi
DID_DETRAN="$(jq -r .did "$ARTEFATOS")"

if [[ -z "${URL_SERVICO:-}" ]]; then
	GATEWAY="$(docker network inspect "$REDE_FABRIC" -f '{{range .IPAM.Config}}{{.Gateway}}{{end}}' 2>/dev/null || true)"
	if [[ -z "$GATEWAY" ]]; then
		errorln "Rede $REDE_FABRIC nao encontrada: rode make up-fabric (ou informe URL_SERVICO)"
		exit 1
	fi
	URL_SERVICO="http://$GATEWAY:$PORTA_SERVICO"
fi

CONFIG="$(jq -cn --arg did "$DID_DETRAN" --arg conta "$CONTA_XRPL_DETRAN" --arg taxa "$TAXA_DETRAN" \
	--argjson prazo "$PRAZO_PAGAMENTO_SEG" --arg url "$URL_SERVICO" '{
	didDetran: $did, contaXRPLDetran: $conta, taxaDetran: $taxa, prazoPagamentoSeg: $prazo,
	urlServico: $url}')"

infoln "Configurando o processo (Detran $DID_DETRAN, servico em $URL_SERVICO)..."
FABRIC_LOGGING_SPEC=ERROR "$INVOCAR" svc-detran cc_transferencia \
	"$(jq -cn --arg c "$CONFIG" '{function: "Configurar", Args: [$c]}')" >/dev/null
"$INVOCAR" svc-detran cc_transferencia '{"function":"ConsultarConfig","Args":[]}' query 2>/dev/null | jq .
successln "Processo configurado."
