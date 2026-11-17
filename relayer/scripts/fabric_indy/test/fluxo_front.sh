#!/usr/bin/env bash
# Fluxo feliz pelo front (API do servidor do front), da AuthN/Z a execucao, e
# auditoria de privacidade das duas chains:
#   config da subida -> carteiras e emissao -> CriarVeiculo -> Solicitar (o
#   front coleta as provas, o cc_transferencia as verifica pelo servico) ->
#   pedido ja em AGUARDANDO_PAGAMENTO; segunda solicitacao da placa recusada ->
#   Pagar (a carteira do comprador paga o vendedor na XRPLEVM) -> o backend
#   registra o pagamento (AGUARDANDO_CRLV) -> relayer e oraculo emitem a nova
#   CRLV -> o backend escuta o AckRecebido e conclui sozinho (CONCLUIDO, novo
#   dono, nova CRLV na carteira do comprador).
# Auditoria: os valores das credenciais (validades unicas deste teste) e os ids
# das CNHs nao podem aparecer em nenhum bloco do Fabric (que guarda as provas
# nos argumentos da transacao) nem em nenhuma transacao ou evento da indy_besu
# gerados durante o teste. O DID do vendedor (publico por desenho) aparece no
# Fabric e, com a execucao, tambem na indy_besu (pacote da emissao).
# Uso: ./fluxo_front.sh   (make channel-emissao, up-xrplevm, channel-pagamento,
#      configurar-processo, up-servico, up-oraculo, up-relayer, up-relayer-pagamento
#      e up-front)

set -euo pipefail

TEST_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$TEST_DIR/../../utils.sh"

FRONT="${FRONT:-http://127.0.0.1:50000}"
SERVICO="${SERVICO:-http://127.0.0.1:8080}"
INDY_RPC="${INDY_RPC:-http://127.0.0.1:8645}"
LOG="${LOG:-${TMPDIR:-/tmp}/fluxo_front.log}"
PRAZO_ACK_SEG="${PRAZO_ACK_SEG:-180}"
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

: >"$LOG"
infoln "Fluxo feliz pelo front ($FRONT, placa $PLACA, log em $LOG)"
FABRIC_INICIO="$(altura_fabric)"
INDY_INICIO="$(cast block-number --rpc-url "$INDY_RPC")"

infoln "Config e artefatos feitos na subida (fora do front)"
CONFIG="$(cc_query cc_transferencia '{"function":"ConsultarConfig","Args":[]}')"
ARTEFATOS="$(curl -s "$SERVICO/artefatos")"
confere "processo configurado" "$(jq -r 'has("didDetran") and has("urlServico")' <<<"$CONFIG" 2>/dev/null)" "true"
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

infoln "Solicitar transferencia (provas verificadas pelo cc_transferencia)"
PEDIDO_REQ="$(jq -cn --arg p "$PLACA" --arg v "$VENDEDOR" --arg c "$COMPRADOR" \
	'{placa: $p, carteiraVendedor: $v, carteiraComprador: $c, valorVeiculo: "50000000000"}')"
RESP="$(api POST /transferencias/pedidos "$PEDIDO_REQ")"
echo "$RESP" >>"$LOG"
confere "solicitacao" "$(status) $(jq -r .ok <<<"$RESP")" "200 true"
PEDIDO="$(jq -r .pedidoID <<<"$RESP")"
detail "pedido $PEDIDO"
confere "situacao" "$(api GET "/veiculos/$PLACA" | jq -r .situacao)" "Em Transferência"

infoln "Segunda solicitacao da mesma placa"
RESP="$(api POST /transferencias/pedidos "$PEDIDO_REQ")"
confere "recusa" "$(status) $(jq -r .erro <<<"$RESP" | grep -o VEICULO_RESERVADO)" "400 VEICULO_RESERVADO"

PEDIDO_JSON="$(api GET "/transferencias/pedidos/$PEDIDO" | jq -c .pedido)"
detail "pedido no Fabric: $PEDIDO_JSON"
confere "estado" "$(jq -r .estado <<<"$PEDIDO_JSON")" "AGUARDANDO_PAGAMENTO"
confere "partes (titulares das provas)" "$(jq -r '"\(.didOrigem) \(.didComprador)"' <<<"$PEDIDO_JSON")" "$DID_VENDEDOR $DID_COMPRADOR"
confere "campos do pedido" "$(jq -r 'keys_unsorted | join(",")' <<<"$PEDIDO_JSON")" \
	"id,estado,didOrigem,didComprador,formato,credDefs,valorVeiculo,contaXRPLOrigem,contaXRPLComprador,prazoPagamento,criadoEm,atualizadoEm,placa,idPagamento,tentativaPagamento,seqPagamento,hashPagamento,crlvAnterior,credDefCRLV,seqEmissao,crlvNova"
confere "CRLV anterior no pedido" "$(jq -r .crlvAnterior <<<"$PEDIDO_JSON")" "$CRLV"
confere "id do pagamento = keccak256 do pedido" "$(jq -r .idPagamento <<<"$PEDIDO_JSON")" "$(cast keccak "$PEDIDO")"

infoln "Execucao: pagamento na XRPLEVM e conclusao pelo backend (ate ${PRAZO_ACK_SEG}s)"
confere "escuta do AckRecebido" "$(api GET /transferencias/escuta | jq -r .conectada)" "true"
XRPLEVM_RPC="${XRPLEVM_RPC:-http://127.0.0.1:8545}"
CONTA_VENDEDOR="$(jq -r .contaXRPLOrigem <<<"$PEDIDO_JSON")"
SALDO_XRP=10 "$TEST_DIR/../../../../xrplevm/scripts/financiar_carteiras.sh" "$COMPRADOR" >>"$LOG" 2>&1
VENDEDOR_ANTES="$(cast balance "$CONTA_VENDEDOR" --rpc-url "$XRPLEVM_RPC")"
RESP="$(api POST "/transferencias/pedidos/$PEDIDO/pagar")"
HASH="$(jq -r .hash <<<"$RESP")"
confere "pagamento enviado pela carteira do comprador" "$(status) $(jq -r '"\(.pedido.estado) \(.pedido.seqPagamento > 0)"' <<<"$RESP")" "200 AGUARDANDO_PAGAMENTO true"
FIM=$((SECONDS + PRAZO_ACK_SEG))
while [[ "$(api GET "/transferencias/pedidos/$PEDIDO" | jq -r .pedido.estado)" != "CONCLUIDO" ]] && ((SECONDS < FIM)); do
	sleep 3
done
DETALHE="$(api GET "/transferencias/pedidos/$PEDIDO")"
PEDIDO_JSON="$(jq -c .pedido <<<"$DETALHE")"
CRLV_NOVA="$(jq -r .crlvNova <<<"$PEDIDO_JSON")"
confere "estado (concluido pelo backend)" "$(jq -r .estado <<<"$PEDIDO_JSON")" "CONCLUIDO"
confere "pagamento registrado pelo backend" "$(api GET /transferencias/escuta | jq -r '"\(.pagamento.pedidoID) \(.pagamento.status)"')" "$PEDIDO success"
confere "hash do pagamento no pedido e no cc_ibc" "$(jq -r '"\(.pedido.hashPagamento) \(.pagamento.resultado.hash)"' <<<"$DETALHE")" "$HASH $HASH"
confere "vendedor recebeu o valor" "$(python3 -c "import sys; print(int(sys.argv[2]) - int(sys.argv[1]))" \
	"$VENDEDOR_ANTES" "$(cast balance "$CONTA_VENDEDOR" --rpc-url "$XRPLEVM_RPC")")" "$(jq -r .valorVeiculo <<<"$PEDIDO_JSON")"
confere "escuta: ultimo pedido concluido" "$(api GET /transferencias/escuta | jq -r .ultimo.pedidoID)" "$PEDIDO"
confere "veiculo (dono, CRLV, situacao)" "$(api GET "/veiculos/$PLACA" | jq -r '"\(.didProprietario) \(.vcCRLVID) \(.situacao)"')" \
	"$DID_COMPRADOR $CRLV_NOVA Regular"
confere "nova CRLV na carteira do comprador" \
	"$(api GET /identidades/emitidas | jq -r --arg id "$CRLV_NOVA" '.[] | select(.id == $id) | "\(.carteira) \(.revogada)"')" "$COMPRADOR false"
confere "CRLV anterior revogada" \
	"$(api GET /identidades/emitidas | jq -r --arg id "$CRLV" '.[] | select(.id == $id) | .revogada')" "true"

infoln "Auditoria de privacidade (blocos gerados durante o teste)"
FABRIC_FIM="$(altura_fabric)"
INDY_FIM="$(cast block-number --rpc-url "$INDY_RPC")"
mkdir -p "$AUDITORIA/fabric"
blocos_fabric "$FABRIC_INICIO" "$FABRIC_FIM" "$AUDITORIA/fabric"
dump_indy "$INDY_INICIO" "$INDY_FIM" "$AUDITORIA/indy.txt"
detail "Fabric: blocos $FABRIC_INICIO a $((FABRIC_FIM - 1)) ($(find "$AUDITORIA/fabric" -name '*.pb' | wc -l) lidos); indy_besu: blocos $INDY_INICIO a $INDY_FIM ($(wc -l <"$AUDITORIA/indy.txt") itens)"
audita "DID do vendedor (controle)" "$DID_VENDEDOR" sim sim
for v in "$VAL_CNH_VENDEDOR" "$VAL_CNH_COMPRADOR" "$VAL_CRLV"; do
	audita "validade ${v//-/}" "${v//-/}" nao nao
done
audita "id $CNH_V" "$CNH_V" nao nao
audita "id $CNH_C" "$CNH_C" nao nao

rm -f "$CARTEIRAS_DIR/$VENDEDOR.json" "$CARTEIRAS_DIR/$COMPRADOR.json"
fim_do_teste "Fluxo pelo front confere, da AuthN/Z a execucao, sem dados pessoais nas chains."
