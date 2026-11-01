#!/usr/bin/env bash
# Fluxo feliz da AuthN/Z pelo front (API do servidor do front), com o relayer em
# container, e auditoria de privacidade das duas chains:
#   config da subida -> carteiras e emissao -> CriarVeiculo -> Solicitar
#   (provas verificadas pelo servico antes do Fabric) -> ack do DetranVerifier ->
#   Avancar -> AGUARDANDO_PAGAMENTO; segunda solicitacao da placa recusada.
# Auditoria: os valores das credenciais (validades unicas deste teste) e os ids
# das CNHs nao podem aparecer em nenhum bloco do Fabric nem em nenhuma
# transacao ou evento da indy_besu gerados durante o teste. O DID do vendedor
# (publico por desenho) tem de aparecer nas duas: prova que a busca funciona.
# Uso: ./fluxo_front.sh   (make configurar-processo, up-servico, up-front e up-relayer)

set -euo pipefail

TEST_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$TEST_DIR/../env.sh"

FRONT="${FRONT:-http://127.0.0.1:50000}"
SERVICO="${SERVICO:-http://127.0.0.1:8080}"
INDY_RPC="${INDY_RPC:-http://127.0.0.1:8645}"
LOG="${LOG:-$RLY_HOME/fluxo_front.log}"
CARTEIRAS_DIR="$TEST_DIR/../../../../credenciais/dados/carteiras"

# dados do teste: as validades sao o "dado pessoal" procurado nas chains
SUFIXO="$(date +%H%M%S)"
PLACA="${PLACA:-T25${SUFIXO}}"
VENDEDOR="fr-vendedor-$SUFIXO"
COMPRADOR="fr-comprador-$SUFIXO"
VAL_CNH_VENDEDOR="2031-07-19"
VAL_CNH_COMPRADOR="2030-05-27"
VAL_CRLV="2027-11-29"

source "$TEST_DIR/fabric_utils.sh"

AUDITORIA="$(mktemp -d)"
trap 'rm -rf "$AUDITORIA"' EXIT

# Uso: api <metodo> <caminho> [json]; imprime o corpo e grava o status HTTP
# (lido com status: api roda em subshell)
api() {
	curl -s -o "$AUDITORIA/corpo" -w '%{http_code}' -X "$1" "$FRONT/api$2" \
		-H 'Content-Type: application/json' ${3:+-d "$3"} >"$AUDITORIA/status"
	cat "$AUDITORIA/corpo"
}

status() {
	cat "$AUDITORIA/status"
}

# altura do detran-channel (proximo bloco)
altura_fabric() {
	(
		set +u
		source "$FABRIC_DIR/scripts/set_env.sh" Detran peer0 >/dev/null
		peer channel getinfo -c detran-channel 2>/dev/null | sed 's/^Blockchain info: //' | jq -r .height
	)
}

# Uso: blocos_fabric <de> <ate> <pasta>: grava os blocos [de, ate) em <pasta>/<n>.pb
blocos_fabric() {
	(
		set +u
		source "$FABRIC_DIR/scripts/set_env.sh" Detran peer0 >/dev/null
		local orderer_port orderer_name orderer_ca b
		orderer_port="$(jq -r '.orderers[0].port' "$CONTEXT_FILE")"
		orderer_name="$(jq -r '.orderers[0].name' "$CONTEXT_FILE")"
		orderer_ca="$NETWORK_DIR/organizations/ordererOrganizations/${DOMAIN}/orderers/${orderer_name}.${DOMAIN}/tls/ca.crt"
		for ((b = $1; b < $2; b++)); do
			peer channel fetch "$b" "$3/$b.pb" -c detran-channel -o "localhost:$orderer_port" \
				--ordererTLSHostnameOverride "$orderer_name.$DOMAIN" --tls --cafile "$orderer_ca" >/dev/null 2>&1
		done
	)
}

# Uso: dump_indy <de> <ate> <arquivo>: input de todas as transacoes e dados e
# topicos de todos os eventos dos blocos [de, ate], em hex minusculo
dump_indy() {
	local b
	: >"$3"
	for ((b = $1; b <= $2; b++)); do
		cast block "$b" --full --json --rpc-url "$INDY_RPC" | jq -r '.transactions[].input' >>"$3"
	done
	cast rpc eth_getLogs "{\"fromBlock\":\"$(printf '0x%x' "$1")\",\"toBlock\":\"$(printf '0x%x' "$2")\"}" \
		--rpc-url "$INDY_RPC" | jq -r '.[] | .data, .topics[]' >>"$3"
	tr 'A-F' 'a-f' <"$3" >"$3.tmp" && mv "$3.tmp" "$3"
}

# Uso: audita <descricao> <texto> <deve aparecer: sim|nao>
audita() {
	local hex fab indy
	hex="$(printf '%s' "$2" | xxd -p | tr -d '\n')"
	fab=nao
	grep -rqaF -- "$2" "$AUDITORIA/fabric" && fab=sim
	indy=nao
	grep -qF -- "$hex" "$AUDITORIA/indy.txt" && indy=sim
	confere "$1 no Fabric" "$fab" "$3"
	confere "$1 na indy_besu" "$indy" "$3"
}

: >"$LOG"
infoln "Fluxo feliz pelo front ($FRONT, placa $PLACA, log em $LOG)"
if ! relayer_em_container; then
	errorln "Relayer em container fora do ar: rode make up-relayer"
	exit 1
fi
FABRIC_INICIO="$(altura_fabric)"
INDY_INICIO="$(cast block-number --rpc-url "$INDY_RPC")"

infoln "Config e artefatos feitos na subida (fora do front)"
CONFIG="$(cc_query cc_transferencia '{"function":"ConsultarConfig","Args":[]}')"
ARTEFATOS="$(curl -s "$SERVICO/artefatos")"
confere "processo configurado" "$(jq -r .portaIBC <<<"$CONFIG")" "detran"
confere "Detran da config = dos artefatos" "$(jq -r .didDetran <<<"$CONFIG")" "$(jq -r .did <<<"$ARTEFATOS")"
confere "artefatos publicados" "$(jq -r '.credenciais | length' <<<"$ARTEFATOS")" "2"
for rota in "GET /transferencias/config" "POST /transferencias/config" "POST /identidades/artefatos" "GET /identidades/artefatos"; do
	api ${rota% *} "${rota#* }" '{}' >/dev/null
	confere "$rota sem rota no front" "$(status)" "404"
done

infoln "Carteiras e emissao pela aba Identidades"
DID_VENDEDOR="$(api POST /identidades/carteiras "{\"nome\":\"$VENDEDOR\"}" | jq -r .did)"
DID_COMPRADOR="$(api POST /identidades/carteiras "{\"nome\":\"$COMPRADOR\"}" | jq -r .did)"
emitir() {
	api POST /identidades/emitir "$1" | jq -r .id
}
CNH_V="$(emitir "$(jq -cn --arg c "$VENDEDOR" --arg v "$VAL_CNH_VENDEDOR" '{tipo: "CNH", carteira: $c, categoria: "B", validade: $v}')")"
CRLV="$(emitir "$(jq -cn --arg c "$VENDEDOR" --arg p "$PLACA" --arg v "$VAL_CRLV" '{tipo: "CRLV", carteira: $c, placa: $p, validade: $v}')")"
CNH_C="$(emitir "$(jq -cn --arg c "$COMPRADOR" --arg v "$VAL_CNH_COMPRADOR" '{tipo: "CNH", carteira: $c, categoria: "AB", validade: $v}')")"
detail "vendedor $DID_VENDEDOR ($CNH_V, $CRLV), comprador $DID_COMPRADOR ($CNH_C)"

infoln "Cadastro do veiculo"
api POST /veiculos "$(jq -cn --arg p "$PLACA" --arg d "$DID_VENDEDOR" --arg c "$CRLV" \
	'{placa: $p, modelo: "Gol", anoFabricacao: "2020", cor: "Prata", didProprietario: $d, vcCRLVID: $c}')" >>"$LOG"
confere "situacao" "$(api GET "/veiculos/$PLACA" | jq -r .situacao)" "Regular"

infoln "Solicitar transferencia (provas verificadas antes do Fabric)"
PEDIDO_REQ="$(jq -cn --arg p "$PLACA" --arg v "$VENDEDOR" --arg c "$COMPRADOR" \
	'{placa: $p, carteiraVendedor: $v, carteiraComprador: $c, valorVeiculo: "50000000000", contaXRPLVendedor: "rVendedor", contaXRPLComprador: "rComprador"}')"
RESP="$(api POST /transferencias/pedidos "$PEDIDO_REQ")"
echo "$RESP" >>"$LOG"
confere "solicitacao" "$(status) $(jq -r .ok <<<"$RESP")" "200 true"
PEDIDO="$(jq -r .pedidoID <<<"$RESP")"
detail "pedido $PEDIDO"
confere "situacao" "$(api GET "/veiculos/$PLACA" | jq -r .situacao)" "Em Transferência"

infoln "Segunda solicitacao da mesma placa"
RESP="$(api POST /transferencias/pedidos "$PEDIDO_REQ")"
confere "recusa" "$(status) $(jq -r .erro <<<"$RESP" | grep -o VEICULO_RESERVADO)" "400 VEICULO_RESERVADO"

infoln "Ack do DetranVerifier entregue pelo relayer em container (ate 120s)"
for ((i = 0; i < 60; i++)); do
	DETALHE="$(api GET "/transferencias/pedidos/$PEDIDO")"
	[[ "$(jq -r .ack.estado <<<"$DETALHE")" != "PENDENTE" ]] && break
	sleep 2
done
confere "ack" "$(jq -r .ack.estado <<<"$DETALHE")" "ACK"
detail "RespostaConsulta: $(jq -c .ack.resposta <<<"$DETALHE")"
confere "ok do DetranVerifier" "$(jq -r .ack.resposta.ok <<<"$DETALHE")" "true"
confere "hashes = os gravados" "$(jq -c .ack.resposta.hashes <<<"$DETALHE")" "$(jq -c '[.pedido.credDefs[].hash]' <<<"$DETALHE")"

infoln "Avancar"
confere "estado" "$(api POST "/transferencias/pedidos/$PEDIDO/avancar" | jq -r .estado)" "AGUARDANDO_PAGAMENTO"
confere "situacao" "$(api GET "/veiculos/$PLACA" | jq -r .situacao)" "Em Transferência"
PEDIDO_JSON="$(api GET "/transferencias/pedidos/$PEDIDO" | jq -c .pedido)"
detail "pedido no Fabric: $PEDIDO_JSON"
confere "campos do pedido" "$(jq -r 'keys_unsorted | join(",")' <<<"$PEDIDO_JSON")" \
	"id,estado,didOrigem,didComprador,formato,credDefs,valorVeiculo,contaXRPLOrigem,contaXRPLComprador,prazoPagamento,seqConsulta,criadoEm,atualizadoEm,placa"

infoln "Auditoria de privacidade (blocos gerados durante o teste)"
FABRIC_FIM="$(altura_fabric)"
INDY_FIM="$(cast block-number --rpc-url "$INDY_RPC")"
mkdir -p "$AUDITORIA/fabric"
blocos_fabric "$FABRIC_INICIO" "$FABRIC_FIM" "$AUDITORIA/fabric"
dump_indy "$INDY_INICIO" "$INDY_FIM" "$AUDITORIA/indy.txt"
detail "Fabric: blocos $FABRIC_INICIO a $((FABRIC_FIM - 1)) ($(find "$AUDITORIA/fabric" -name '*.pb' | wc -l) lidos); indy_besu: blocos $INDY_INICIO a $INDY_FIM ($(wc -l <"$AUDITORIA/indy.txt") itens)"
audita "DID do vendedor (controle)" "$DID_VENDEDOR" sim
for v in "$VAL_CNH_VENDEDOR" "$VAL_CNH_COMPRADOR" "$VAL_CRLV"; do
	audita "validade ${v//-/}" "${v//-/}" nao
done
audita "id $CNH_V" "$CNH_V" nao
audita "id $CNH_C" "$CNH_C" nao

rm -f "$CARTEIRAS_DIR/$VENDEDOR.json" "$CARTEIRAS_DIR/$COMPRADOR.json"
fim_do_teste "Fluxo feliz pelo front confere, sem dados pessoais nas chains."
