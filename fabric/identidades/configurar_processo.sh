#!/usr/bin/env bash
# Configura o processo de transferencia no cc_transferencia: DID do
# Detran (dos artefatos publicados), conta e taxa do Detran, prazo de pagamento
# URL do servico de credenciais que verifica as provas, a emissao da nova CRLV
# por IBC (CredDef da CRLV, porta, canal e timeout) e o pagamento na XRPLEVM
# (porta, canal, timeout e chainId). Feito na subida do ambiente, antes do front;
# os channels vem dos paths do relayer (make channel-emissao e channel-pagamento)
# ou de CANAL_EMISSAO e CANAL_PAGAMENTO, e ficam vazios se ainda nao existem.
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
# emissao da nova CRLV: o canal so existe depois do handshake (fica vazio ate la)
PORTA_EMISSAO="${PORTA_EMISSAO:-emissao}"
EMISSAO_PATH_NAME="${EMISSAO_PATH_NAME:-fabric_detran-indy_besu-emissao}"
RLY_BINARY="${RLY_BINARY:-$PROJETO/relayer/build/yrly}"
RLY_HOME="${RLY_HOME:-$PROJETO/relayer/home/fabric_indy}"
if [[ -z "${CANAL_EMISSAO:-}" && -x "$RLY_BINARY" ]]; then
	CANAL_EMISSAO="$("$RLY_BINARY" --home "$RLY_HOME" paths list --json 2>/dev/null |
		jq -r --arg p "$EMISSAO_PATH_NAME" '.[$p].src["channel-id"] // empty' || true)"
fi
CANAL_EMISSAO="${CANAL_EMISSAO:-}"
# timeout longo do pacote da emissao: se ainda assim expirar, o backend reenvia
# o mesmo pedido (ReenviarEmissao)
TIMEOUT_PACOTE_SEG="${TIMEOUT_PACOTE_SEG:-86400}"

# pagamento na XRPLEVM: o Fabric e o destino do path (a XRPLEVM e a origem), entao o
# channel do lado do Fabric e o dst; vazio ate o make channel-pagamento
PORTA_PAGAMENTO="${PORTA_PAGAMENTO:-fabric-events}"
PAGAMENTO_PATH_NAME="${PAGAMENTO_PATH_NAME:-xrplevm-a-fabric-pagamento}"
RLY_HOME_PAGAMENTO="${RLY_HOME_PAGAMENTO:-$PROJETO/relayer/home/xrpl_fabric}"
if [[ -z "${CANAL_PAGAMENTO:-}" && -x "$RLY_BINARY" ]]; then
	CANAL_PAGAMENTO="$("$RLY_BINARY" --home "$RLY_HOME_PAGAMENTO" paths list --json 2>/dev/null |
		jq -r --arg p "$PAGAMENTO_PATH_NAME" '.[$p].dst["channel-id"] // empty' || true)"
fi
CANAL_PAGAMENTO="${CANAL_PAGAMENTO:-}"
# prazo do pacote do pagamento: expirado, a XRPLEVM nao executou e a VP pode ir de novo
TIMEOUT_PAGAMENTO_SEG="${TIMEOUT_PAGAMENTO_SEG:-3600}"
# chainId EVM da xrplevm-a (xrplevm_1450001-1), exigido na transacao assinada
CHAIN_ID_PAGAMENTO="${CHAIN_ID_PAGAMENTO:-1450001}"

if [[ ! -f "$ARTEFATOS" ]]; then
	errorln "Artefatos do Detran nao encontrados em $ARTEFATOS: rode make detran-artefatos"
	exit 1
fi
DID_DETRAN="$(jq -r .did "$ARTEFATOS")"
CRED_DEF_CRLV="$(jq -r '.credenciais[] | select(.nome == "CRLV") | .cred_def_id' "$ARTEFATOS")"
if [[ -z "$CRED_DEF_CRLV" ]]; then
	errorln "CredDef da CRLV nao encontrada em $ARTEFATOS: rode make detran-artefatos"
	exit 1
fi

if [[ -z "${URL_SERVICO:-}" ]]; then
	GATEWAY="$(docker network inspect "$REDE_FABRIC" -f '{{range .IPAM.Config}}{{.Gateway}}{{end}}' 2>/dev/null || true)"
	if [[ -z "$GATEWAY" ]]; then
		errorln "Rede $REDE_FABRIC nao encontrada: rode make up-fabric (ou informe URL_SERVICO)"
		exit 1
	fi
	URL_SERVICO="http://$GATEWAY:$PORTA_SERVICO"
fi

CONFIG="$(jq -cn --arg did "$DID_DETRAN" --arg conta "$CONTA_XRPL_DETRAN" --arg taxa "$TAXA_DETRAN" \
	--argjson prazo "$PRAZO_PAGAMENTO_SEG" --arg url "$URL_SERVICO" --arg crlv "$CRED_DEF_CRLV" \
	--arg porta "$PORTA_EMISSAO" --arg canal "$CANAL_EMISSAO" --argjson timeout "$TIMEOUT_PACOTE_SEG" \
	--arg portaPag "$PORTA_PAGAMENTO" --arg canalPag "$CANAL_PAGAMENTO" \
	--argjson timeoutPag "$TIMEOUT_PAGAMENTO_SEG" --argjson chainPag "$CHAIN_ID_PAGAMENTO" '{
	didDetran: $did, contaXRPLDetran: $conta, taxaDetran: $taxa, prazoPagamentoSeg: $prazo,
	urlServico: $url, credDefCRLV: $crlv, portaEmissao: $porta, canalEmissao: $canal,
	timeoutPacoteSeg: $timeout, portaPagamento: $portaPag, canalPagamento: $canalPag,
	timeoutPagamentoSeg: $timeoutPag, chainIdPagamento: $chainPag}')"

infoln "Configurando o processo (Detran $DID_DETRAN, servico em $URL_SERVICO, emissao em ${CANAL_EMISSAO:-<sem channel>}, pagamento em ${CANAL_PAGAMENTO:-<sem channel>})..."
FABRIC_LOGGING_SPEC=ERROR "$INVOCAR" svc-detran cc_transferencia \
	"$(jq -cn --arg c "$CONFIG" '{function: "Configurar", Args: [$c]}')" >/dev/null
"$INVOCAR" svc-detran cc_transferencia '{"function":"ConsultarConfig","Args":[]}' query 2>/dev/null | jq .
successln "Processo configurado."
