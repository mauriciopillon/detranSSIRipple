#!/usr/bin/env bash
# Fluxo feliz da AuthN/Z com AnonCreds contra a Indy-Besu:
#   Configurar -> carteiras e emissao pelo servico -> CriarVeiculo -> provas
#   verificadas pelo servico -> SolicitarTransferencia (ConsultaPartes ANONCREDS
#   por IBC ao DetranVerifier) -> relayer (pacote e ack) -> AvancarPedido
# Depois, duas recusas no AvancarPedido (pedidos em veiculos extras, que ficam
# reservados): hash de CredDef diferente do registrado e CredDef desconhecida.
# Uso: ./fluxo_feliz.sh   (servico de credenciais no ar: make up-servico)

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/env.sh"

PORTA="${PORTA:-detran}"
DETRAN_PATH_NAME="${DETRAN_PATH_NAME:-fabric_detran-indy_besu-detran}"
SERVICO="${SERVICO:-http://127.0.0.1:8080}"
LOG="${LOG:-$RLY_HOME/fluxo_feliz.log}"
CARTEIRAS_DIR="$SCRIPT_DIR/../../../credenciais/dados/carteiras"

# dados do teste
SUFIXO="$(date +%H%M%S)"
PLACA="${PLACA:-T24${SUFIXO}}"
VENDEDOR="ff-vendedor-$SUFIXO"
COMPRADOR="ff-comprador-$SUFIXO"

source "$SCRIPT_DIR/fabric_utils.sh"

CANAL="${CANAL:-$(canal_do_path "$DETRAN_PATH_NAME")}"
if [[ -z "$CANAL" ]]; then
	errorln "Path $DETRAN_PATH_NAME sem channel no home do relayer: rode make channel-detran"
	exit 1
fi
CONTAINER=0
relayer_em_container && CONTAINER=1

# Uso: chama <metodo> <caminho> [json]
chama() {
	curl -s -X "$1" "$SERVICO$2" -H 'Content-Type: application/json' ${3:+-d "$3"}
}

# veredito do servico para a carteira no papel (prova, assinatura e verificacao)
veredito() {
	local p r
	p="$(chama POST /pedidos "$(jq -cn --arg p "$2" --arg placa "$PLACA" '{papel: $p, placa: $placa}')")"
	r="$(chama POST /provar "$(jq -cn --arg c "$1" --argjson p "$(jq -c .pedido <<<"$p")" '{carteira: $c, pedido: $p}')")"
	chama POST /verificar "$(jq -cn --arg id "$(jq -r .id <<<"$p")" --argjson prova "$(jq -c .prova <<<"$r")" \
		--arg a "$(jq -r .assinatura <<<"$r")" '{pedido: $id, prova: $prova, assinatura: $a}')"
}

veiculo() {
	cc_query cc_veiculo "{\"function\":\"GetVeiculo\",\"Args\":[\"$1\"]}" | jq -r .situacao
}

criar_veiculo() {
	cc_invoke cc_veiculo "$(jq -cn --arg p "$1" --arg d "$DID_VENDEDOR" --arg c "$2" \
		'{function: "CriarVeiculo", Args: [$p, "Gol", "2020", "Prata", $d, $c]}')"
}

# Uso: solicitar <placa> <credDefs json>; imprime a sequencia do ConsultaPartes
solicitar() {
	local seq
	seq="$(cc_query cc_ibc "{\"function\":\"QueryNextSequenceSend\",\"Args\":[\"$PORTA\",\"$CANAL\"]}")"
	cc_invoke cc_transferencia "$(jq -cn --arg p "$1" --arg dv "$DID_VENDEDOR" --arg dc "$DID_COMPRADOR" --arg cd "$2" \
		'{function: "SolicitarTransferencia", Args: [$p, $dv, $dc, "ANONCREDS", $cd, "50000000000", "rVendedor", "rComprador"]}')" || return 1
	echo "$seq"
}

relay() {
	if ((CONTAINER == 1)); then
		detail "relayer em container ligado: aguardando o pacote e o ack (ate 120s)"
	else
		"${RLY[@]}" tx relay "$DETRAN_PATH_NAME" >>"$LOG" 2>&1
		"${RLY[@]}" tx relay-acknowledgements "$DETRAN_PATH_NAME" >>"$LOG" 2>&1
	fi
}

pedido_da_seq() {
	cc_query cc_transferencia "{\"function\":\"PedidoPorSequencia\",\"Args\":[\"$CANAL\",\"$1\"]}"
}

pedido() {
	cc_query cc_transferencia "{\"function\":\"ConsultarPedido\",\"Args\":[\"$1\"]}"
}

: >"$LOG"
infoln "Fluxo feliz da AuthN/Z ($PORTA/$CANAL, placa $PLACA, relayer em container: $CONTAINER, log em $LOG)"

confere "servico no ar" "$(chama GET /saude | jq -r .ok)" "true"
DID_DETRAN="$(chama POST /artefatos | jq -r .did)"

infoln "Configurar (cc_transferencia)"
CONFIG="$(jq -cn --arg porta "$PORTA" --arg canal "$CANAL" --arg did "$DID_DETRAN" '{
	portaIBC: $porta, canalIndy: $canal, didDetran: $did, contaXRPLDetran: "rDetranTaxa",
	taxaDetran: "1000000", timeoutPacoteSeg: 600, prazoPagamentoSeg: 86400}')"
cc_invoke cc_transferencia "$(jq -cn --arg c "$CONFIG" '{function: "Configurar", Args: [$c]}')"
confere "canalIndy" "$(cc_query cc_transferencia '{"function":"ConsultarConfig","Args":[]}' | jq -r .canalIndy)" "$CANAL"

infoln "Carteiras e emissao pelo servico"
DID_VENDEDOR="$(chama POST /carteiras "{\"nome\":\"$VENDEDOR\"}" | jq -r .did)"
DID_COMPRADOR="$(chama POST /carteiras "{\"nome\":\"$COMPRADOR\"}" | jq -r .did)"
chama POST /emitir "$(jq -cn --arg c "$VENDEDOR" '{tipo: "CNH", carteira: $c, valores: {categoria: "B", validade: "20310101"}}')" >/dev/null
CRLV="$(chama POST /emitir "$(jq -cn --arg c "$VENDEDOR" --arg p "$PLACA" '{tipo: "CRLV", carteira: $c, valores: {placa: $p, validade: "20271231"}}')" | jq -r .id)"
chama POST /emitir "$(jq -cn --arg c "$COMPRADOR" '{tipo: "CNH", carteira: $c, valores: {categoria: "AB", validade: "20300615"}}')" >/dev/null
detail "vendedor $DID_VENDEDOR (CNH e $CRLV), comprador $DID_COMPRADOR (CNH)"

infoln "CriarVeiculo (cc_veiculo)"
criar_veiculo "$PLACA" "$CRLV"
confere "situacao" "$(veiculo "$PLACA")" "Regular"

infoln "Provas AnonCreds verificadas pelo servico"
V_VENDEDOR="$(veredito "$VENDEDOR" vendedor)"
V_COMPRADOR="$(veredito "$COMPRADOR" comprador)"
confere "veredito do vendedor" "$(jq -r .valida <<<"$V_VENDEDOR")" "true"
confere "veredito do comprador" "$(jq -r .valida <<<"$V_COMPRADOR")" "true"
confere "titular do vendedor" "$(jq -r .titular <<<"$V_VENDEDOR")" "$DID_VENDEDOR"
# CredDefs das duas provas, sem repetir (a CNH aparece nas duas)
CRED_DEFS="$(jq -cs '[.[].credDefs[] | {id, hash}] | unique_by(.id)' <<<"$V_VENDEDOR$V_COMPRADOR")"
detail "CredDefs: $CRED_DEFS"

infoln "SolicitarTransferencia (cc_transferencia -> cc_veiculo e cc_ibc por C2C)"
SEQ="$(solicitar "$PLACA" "$CRED_DEFS")"
PEDIDO="$(pedido_da_seq "$SEQ")"
detail "pedido $PEDIDO, ConsultaPartes na sequencia $SEQ"
PEDIDO_JSON="$(pedido "$PEDIDO")"
confere "estado do pedido" "$(jq -r .estado <<<"$PEDIDO_JSON")" "AGUARDANDO_IDENTIDADE"
confere "formato" "$(jq -r .formato <<<"$PEDIDO_JSON")" "ANONCREDS"
confere "CredDefs gravadas" "$(jq -c .credDefs <<<"$PEDIDO_JSON")" "$CRED_DEFS"
confere "situacao" "$(veiculo "$PLACA")" "Em Transferência"
# com o container ligado o pacote pode ja ter sido entregue
if ((CONTAINER == 0)); then
	confere "ack antes do relay" "$(cc_query cc_ibc "{\"function\":\"QueryAck\",\"Args\":[\"$PORTA\",\"$CANAL\",\"$SEQ\"]}" | jq -r .estado)" "PENDENTE"
fi

infoln "Segunda reserva da mesma placa"
if solicitar "$PLACA" "$CRED_DEFS" >/dev/null; then
	errorln "a segunda SolicitarTransferencia deveria ser recusada"
	FALHAS=$((FALHAS + 1))
else
	confere "recusa" "$(grep -o 'VEICULO_RESERVADO' "$LOG" | tail -1)" "VEICULO_RESERVADO"
fi

infoln "Relayer: ConsultaPartes ao DetranVerifier e RespostaConsulta de volta"
relay
ACK="$(esperar_ack "$PORTA" "$CANAL" "$SEQ")"
confere "ack depois do relay" "$(jq -r .estado <<<"$ACK")" "ACK"
confere_evento "AckRecebido {\"porta\":\"$PORTA\",\"canal\":\"$CANAL\",\"sequencia\":$SEQ}"
RESPOSTA="$(jq -r .ack <<<"$ACK" | base64 -d)"
detail "RespostaConsulta: $RESPOSTA"
confere "ok do DetranVerifier" "$(jq -r .ok <<<"$RESPOSTA")" "true"
confere "hashes = os do servico" "$(jq -c .hashes <<<"$RESPOSTA")" "$(jq -c '[.[].hash]' <<<"$CRED_DEFS")"

infoln "AvancarPedido (cc_transferencia le o ack pelo QueryAck)"
cc_invoke cc_transferencia "{\"function\":\"AvancarPedido\",\"Args\":[\"$PEDIDO\"]}"
PEDIDO_JSON="$(pedido "$PEDIDO")"
confere "estado do pedido" "$(jq -r .estado <<<"$PEDIDO_JSON")" "AGUARDANDO_PAGAMENTO"
detail "prazo de pagamento: $(jq -r .prazoPagamento <<<"$PEDIDO_JSON")"
confere "situacao" "$(veiculo "$PLACA")" "Em Transferência"

# Uso: recusa <nome> <credDefs json> <erro esperado no AvancarPedido>
recusa() {
	local placa seq id
	placa="${PLACA}$1"
	infoln "Recusa: $2"
	criar_veiculo "$placa" "$CRLV-$1"
	seq="$(solicitar "$placa" "$3")"
	id="$(pedido_da_seq "$seq")"
	relay
	confere "ack ($1)" "$(esperar_ack "$PORTA" "$CANAL" "$seq" | jq -r .estado)" "ACK"
	if cc_invoke cc_transferencia "{\"function\":\"AvancarPedido\",\"Args\":[\"$id\"]}"; then
		errorln "o AvancarPedido de $id deveria ser recusado"
		FALHAS=$((FALHAS + 1))
	else
		confere "motivo ($1)" "$(grep -oF "$4" "$LOG" | tail -1)" "$4"
	fi
	confere "estado ($1)" "$(pedido "$id" | jq -r .estado)" "AGUARDANDO_IDENTIDADE"
}

CD_CNH="$(jq -r '.credDefs[0].id' <<<"$V_COMPRADOR")"
recusa H "hash da CredDef diferente do registrado no Indy" \
	"$(jq -c --arg h "$(cast keccak outra)" '.[0].hash = $h' <<<"$CRED_DEFS")" \
	"IDENTIDADE_REPROVADA: hash da CredDef $(jq -r '.[0].id' <<<"$CRED_DEFS") divergente"
CD_X="${CD_CNH%:*}:9.9/detran"
recusa X "CredDef desconhecida no Indy" \
	"$(jq -cn --arg id "$CD_X" --arg h "$(cast keccak "$CD_X")" '[{id: $id, hash: $h}]')" \
	"IDENTIDADE_REPROVADA: recusado pelo Indy: CredDef desconhecida"

rm -f "$CARTEIRAS_DIR/$VENDEDOR.json" "$CARTEIRAS_DIR/$COMPRADOR.json"
fim_do_teste "Fluxo feliz confere."
