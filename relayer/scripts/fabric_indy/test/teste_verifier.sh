#!/usr/bin/env bash
# Teste do DetranVerifier, com pacotes ANONCREDS enviados pelo cc_ibc:
#   1. DIDs das carteiras e CredDefs do Detran -> ok, hashes iguais aos do
#      servico (veredito) e ao cast keccak dos ids; consultar (sem IBC) igual
#   2. CredDef desconhecida -> recusa
#   3. DID invalido -> recusa
#   4. ConsultaPartes no formato antigo -> fora do formato
# Uso: ./teste_verifier.sh   (servico de credenciais no ar: make up-servico)

set -euo pipefail

TEST_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$TEST_DIR/../env.sh"

PORTA="${PORTA:-detran}"
MSG_PATH_NAME="${MSG_PATH_NAME:-fabric_detran-indy_besu-detran}"
SERVICO="${SERVICO:-http://127.0.0.1:8080}"
INDY_RPC="${INDY_RPC:-http://127.0.0.1:8645}"
DEPLOY_FILE="${DEPLOY_FILE:-$TEST_DIR/../../../../indy-besu/deployments/indy_besu.json}"
LOG="${LOG:-$RLY_HOME/teste_verifier.log}"
SUFIXO="$(date +%H%M%S)"
VENDEDOR="ver-vendedor-$SUFIXO"
COMPRADOR="ver-comprador-$SUFIXO"
PLACA="T23$SUFIXO"

source "$TEST_DIR/fabric_utils.sh"

CANAL="${CANAL:-$(canal_do_path "$MSG_PATH_NAME")}"
if [[ -z "$CANAL" ]]; then
	errorln "Path $MSG_PATH_NAME sem channel no home do relayer: rode make channel-detran"
	exit 1
fi
VERIFIER="$(jq -r '.detran_verifier // empty' "$DEPLOY_FILE")"
if [[ -z "$VERIFIER" ]]; then
	errorln "DetranVerifier fora de $DEPLOY_FILE: rode make indy-deploy-verifier"
	exit 1
fi

# Uso: chama <metodo> <caminho> [json]
chama() {
	curl -s -X "$1" "$SERVICO$2" -H 'Content-Type: application/json' ${3:+-d "$3"}
}

# envia a mensagem pelo cc_ibc e imprime a sequencia
enviar() {
	local seq b64 ts
	seq="$(cc_query cc_ibc "{\"function\":\"QueryNextSequenceSend\",\"Args\":[\"$PORTA\",\"$CANAL\"]}")"
	b64="$(printf '%s' "$1" | base64 -w0)"
	ts=$((($(date +%s) + 600) * 1000000000))
	cc_invoke cc_ibc "{\"function\":\"SendPacket\",\"Args\":[\"$PORTA\",\"$CANAL\",\"$b64\",\"$ts\"]}"
	echo "$seq"
}

relay() {
	"${RLY[@]}" tx relay "$MSG_PATH_NAME" >>"$LOG" 2>&1
	"${RLY[@]}" tx relay-acknowledgements "$MSG_PATH_NAME" >>"$LOG" 2>&1
}

# envia, entrega e imprime o ack recebido pelo Fabric (ou o estado, se nao
# houver ack: roda em subshell, entao a falha aparece na comparacao do ack)
consulta_ibc() {
	local seq res
	seq="$(enviar "$1")"
	relay
	res="$(cc_query cc_ibc "{\"function\":\"QueryAck\",\"Args\":[\"$PORTA\",\"$CANAL\",\"$seq\"]}")"
	if [[ "$(jq -r .estado <<<"$res")" != "ACK" ]]; then
		echo "seq $seq sem ack: $res"
		return
	fi
	detail "seq $seq: ack recebido pelo Fabric" >&2
	jq -r '.ack // empty' <<<"$res" | base64 -d
}

# Uso: pacote <dids json> <credDefs json>
pacote() {
	jq -cn --arg id "TRF-T23-$SUFIXO" --argjson d "$1" --argjson c "$2" \
		'{pedidoID: $id, formato: "ANONCREDS", dids: $d, credDefs: $c}'
}

# veredito do servico para a carteira no papel (prova, assinatura e verificacao)
veredito() {
	local p r
	p="$(chama POST /pedidos "$(jq -cn --arg p "$2" --arg placa "$PLACA" '{papel: $p, placa: $placa}')")"
	r="$(chama POST /provar "$(jq -cn --arg c "$1" --argjson p "$(jq -c .pedido <<<"$p")" '{carteira: $c, pedido: $p}')")"
	chama POST /verificar "$(jq -cn --arg id "$(jq -r .id <<<"$p")" --argjson prova "$(jq -c .prova <<<"$r")" \
		--arg a "$(jq -r .assinatura <<<"$r")" '{pedido: $id, prova: $prova, assinatura: $a}')"
}

: >"$LOG"

if relayer_em_container; then
	detail "Parando o relayer em container durante o teste..."
	docker stop relayer_fabric_indy >/dev/null
	trap 'detail "Religando o relayer em container..."; docker start relayer_fabric_indy >/dev/null' EXIT
fi
infoln "Teste do DetranVerifier $VERIFIER ($PORTA/$CANAL, log em $LOG)"

confere "servico no ar" "$(chama GET /saude | jq -r .ok)" "true"
ARTEFATOS="$(chama POST /artefatos)"
DID_DETRAN="$(jq -r .did <<<"$ARTEFATOS")"
confere "DID do Detran no contrato" "$(cast call "$VERIFIER" 'didDetran()(string)' --rpc-url "$INDY_RPC")" "\"$DID_DETRAN\""
CD_CNH="$(jq -r '.credenciais[] | select(.nome == "CNH") | .credDef.id' <<<"$ARTEFATOS")"
CD_CRLV="$(jq -r '.credenciais[] | select(.nome == "CRLV") | .credDef.id' <<<"$ARTEFATOS")"

infoln "Carteiras, emissao e provas pelo servico (placa $PLACA)"
DID_VENDEDOR="$(chama POST /carteiras "{\"nome\":\"$VENDEDOR\"}" | jq -r .did)"
DID_COMPRADOR="$(chama POST /carteiras "{\"nome\":\"$COMPRADOR\"}" | jq -r .did)"
chama POST /emitir "$(jq -cn --arg c "$VENDEDOR" '{tipo: "CNH", carteira: $c, valores: {categoria: "B", validade: "20310101"}}')" >/dev/null
chama POST /emitir "$(jq -cn --arg c "$VENDEDOR" --arg p "$PLACA" '{tipo: "CRLV", carteira: $c, valores: {placa: $p, validade: "20271231"}}')" >/dev/null
chama POST /emitir "$(jq -cn --arg c "$COMPRADOR" '{tipo: "CNH", carteira: $c, valores: {categoria: "AB", validade: "20300615"}}')" >/dev/null
V_VENDEDOR="$(veredito "$VENDEDOR" vendedor)"
V_COMPRADOR="$(veredito "$COMPRADOR" comprador)"
confere "veredito do vendedor" "$(jq -r .valida <<<"$V_VENDEDOR")" "true"
confere "veredito do comprador" "$(jq -r .valida <<<"$V_COMPRADOR")" "true"
hash_servico() {
	jq -rs --arg id "$1" '[.[].credDefs[] | select(.id == $id) | .hash] | unique | join(",")' <<<"$V_VENDEDOR$V_COMPRADOR"
}

DIDS="$(jq -cn --arg a "$DID_VENDEDOR" --arg b "$DID_COMPRADOR" '[$a, $b]')"

infoln "Caso 1: consulta aprovada"
DADOS="$(pacote "$DIDS" "$(jq -cn --arg a "$CD_CRLV" --arg b "$CD_CNH" '[$a, $b]')")"
ACK="$(consulta_ibc "$DADOS")"
detail "ack: $ACK"
confere "ok" "$(jq -r .ok <<<"$ACK")" "true"
confere "hash da CRLV = servico" "$(jq -r '.hashes[0]' <<<"$ACK")" "$(hash_servico "$CD_CRLV")"
confere "hash da CNH = servico" "$(jq -r '.hashes[1]' <<<"$ACK")" "$(hash_servico "$CD_CNH")"
confere "hash da CNH = cast keccak" "$(jq -r '.hashes[1]' <<<"$ACK")" "$(cast keccak "$CD_CNH")"
confere "consultar (sem IBC) = ack" \
	"$(cast call "$VERIFIER" 'consultar(bytes)(bytes)' "$(cast from-utf8 "$DADOS")" --rpc-url "$INDY_RPC" | cast to-ascii)" "$ACK"
confere_evento "AckRecebido {\"porta\":\"$PORTA\",\"canal\":\"$CANAL\",\"sequencia\":$(($(cc_query cc_ibc "{\"function\":\"QueryNextSequenceSend\",\"Args\":[\"$PORTA\",\"$CANAL\"]}") - 1))}"

infoln "Caso 2: CredDef desconhecida"
CD_X="$DID_DETRAN/anoncreds/v0/CLAIM_DEF/$DID_DETRAN:CNH:9.9/detran"
ACK="$(consulta_ibc "$(pacote "$DIDS" "$(jq -cn --arg a "$CD_CNH" --arg b "$CD_X" '[$a, $b]')")")"
confere "ack" "$ACK" "{\"ok\":false,\"motivo\":\"CredDef desconhecida: $CD_X\",\"hashes\":[]}"

infoln "Caso 3: DID invalido"
ACK="$(consulta_ibc "$(pacote "[\"$DID_VENDEDOR\",\"did:ethr:0xzz\"]" "[\"$CD_CNH\"]")")"
confere "ack" "$ACK" '{"ok":false,"motivo":"DID invalido: did:ethr:0xzz","hashes":[]}'

infoln "Caso 4: formato antigo (ConsultaPartes da ponte)"
ACK="$(consulta_ibc "{\"pedidoID\":\"TRF-T23\",\"dids\":$DIDS,\"vcs\":[\"CNH-1\"]}")"
confere "ack" "$ACK" '{"ok":false,"motivo":"ConsultaPartes fora do formato","hashes":[]}'

rm -f "$TEST_DIR/../../../../credenciais/dados/carteiras/$VENDEDOR.json" \
	"$TEST_DIR/../../../../credenciais/dados/carteiras/$COMPRADOR.json"
fim_do_teste "Todos os casos conferem."
