#!/usr/bin/env bash
# Copyright (c) 2026 Rian Carlos Valcanaia - Licensed under MIT License
#
# Cadastro inicial: clientes e veiculos que ja existem antes da AuthN/Z.
#   clientes.csv -> carteira no servico de credenciais e CNH emitida pelo Detran
#   veiculos.csv -> CRLV emitida ao proprietario e CriarVeiculo no cc_veiculo
#   clientes.csv -> saldo na XRPLEVM na conta do DID (a AuthN/Z parte de clientes
#                   ja cadastrados e com valor em conta)
# Pode rodar de novo: pula o veiculo ja cadastrado, a credencial ja emitida e a
# conta que ja tem o saldo. A carteira de um cliente que existe mas nao tem CNH
# nesta rede (sobrou de uma rede anterior) e recriada, porque as credenciais
# antigas nao provam mais.
# Uso (depois de make configurar-processo, up-servico e up-xrplevm):
#   ./cadastro_inicial.sh [clientes.csv] [veiculos.csv]
#   CADASTRO_PARALELO: clientes/veiculos cadastrados ao mesmo tempo (padrao 8)

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJETO="$(cd "$SCRIPT_DIR/../.." && pwd)"
source "$PROJETO/relayer/scripts/utils.sh"

INVOCAR="$SCRIPT_DIR/invocar.sh"
DADOS="$PROJETO/fabric/dados_iniciais"
CLIENTES="${1:-$DADOS/clientes.csv}"
VEICULOS="${2:-$DADOS/veiculos.csv}"
SERVICO="${SERVICO:-http://127.0.0.1:8080}"
XRPLEVM_RPC="${XRPLEVM_RPC:-http://127.0.0.1:8545}"
export FABRIC_LOGGING_SPEC=ERROR

# Uso: svc <metodo> <caminho> [json]
svc() {
	curl -sf -X "$1" "$SERVICO$2" -H 'Content-Type: application/json' ${3:+-d "$3"}
}

# AAAA-MM-DD -> AAAAMMDD (formato das credenciais)
data() {
	echo "${1//-/}"
}

command -v cast >/dev/null || {
	errorln "cast nao encontrado no PATH: rode make env (o .tools entra no PATH pelo make)"
	exit 1
}
if [[ "$(svc GET /saude | jq -r .ok 2>/dev/null)" != "true" ]]; then
	errorln "Servico de credenciais fora do ar em $SERVICO: rode make up-servico"
	exit 1
fi
svc GET /artefatos >/dev/null || {
	errorln "Artefatos do Detran nao publicados nesta rede: rode make configurar-processo"
	exit 1
}
if ! cast chain-id --rpc-url "$XRPLEVM_RPC" >/dev/null 2>&1; then
	errorln "XRPLEVM fora do ar em $XRPLEVM_RPC: rode make up-xrplevm (os clientes recebem saldo no cadastro)"
	exit 1
fi

# clientes e veiculos em paralelo (CADASTRO_PARALELO por vez): o servico serializa
# as gravacoes e cada veiculo so grava a propria placa no cc_veiculo
PARALELO="${CADASTRO_PARALELO:-8}"
[[ "$PARALELO" =~ ^[1-9][0-9]*$ ]] || { errorln "CADASTRO_PARALELO invalido: $PARALELO"; exit 1; }
TMP_CAD="$(mktemp -d)"
trap 'rm -rf "$TMP_CAD"' EXIT

# carteira pelo nome (vazio se nao existe): so a do cliente, sem ler todas
carteira() {
	svc GET "/carteiras/$1" 2>/dev/null || true
}

# Uso: cliente "nome,categoria,validade"
cliente() {
	local nome categoria validade tem_cnh resumo did cnh
	IFS=, read -r nome categoria validade <<<"$1"
	tem_cnh="$(jq -r --arg c "$nome" '[.[] | select(.tipo == "CNH" and .carteira == $c and (.revogada | not))] | length' \
		"$TMP_CAD/emitidas.json")"
	# as carteiras ficam no servico (na baia, em outra maquina): so pela API
	resumo="$(carteira "$nome")"
	if [[ -n "$resumo" && "$tem_cnh" == "0" ]]; then
		detail "$nome: carteira sem CNH nesta rede, recriada"
		resumo="$(svc POST /carteiras "$(jq -cn --arg n "$nome" '{nome: $n, recriar: true}')")"
	elif [[ -z "$resumo" ]]; then
		resumo="$(svc POST /carteiras "$(jq -cn --arg n "$nome" '{nome: $n}')")"
		tem_cnh=0
	fi
	did="$(jq -r .did <<<"$resumo")"
	if [[ "$tem_cnh" == "0" ]]; then
		cnh="$(svc POST /emitir "$(jq -cn --arg c "$nome" --arg cat "$categoria" --arg v "$(data "$validade")" \
			'{tipo: "CNH", carteira: $c, valores: {categoria: $cat, validade: $v}}')" | jq -r .id)"
		detail "$nome ($did): $cnh categoria $categoria"
	else
		detail "$nome ($did): CNH ja emitida"
	fi
}

# Uso: veiculo "placa,modelo,ano,cor,proprietario,validade"
veiculo() {
	local placa modelo ano cor proprietario validade did crlv
	IFS=, read -r placa modelo ano cor proprietario validade <<<"$1"
	if "$INVOCAR" svc-detran cc_veiculo "{\"function\":\"GetVeiculo\",\"Args\":[\"$placa\"]}" query >/dev/null 2>&1; then
		detail "$placa: ja cadastrado"
		return 0
	fi
	did="$(carteira "$proprietario" | jq -r '.did // empty')"
	if [[ -z "$did" ]]; then
		errorln "$placa: proprietario $proprietario nao esta nos clientes"
		return 1
	fi
	# CRLV ja emitida ao proprietario numa execucao interrompida e reaproveitada
	crlv="$(jq -r --arg c "$proprietario" --arg p "$placa" \
		'[.[] | select(.tipo == "CRLV" and .carteira == $c and .valores.placa == $p and (.revogada | not))][0].id // empty' \
		"$TMP_CAD/emitidas.json")"
	if [[ -z "$crlv" ]]; then
		crlv="$(svc POST /emitir "$(jq -cn --arg c "$proprietario" --arg p "$placa" --arg v "$(data "$validade")" \
			'{tipo: "CRLV", carteira: $c, valores: {placa: $p, validade: $v}}')" | jq -r .id)"
	fi
	"$INVOCAR" svc-detran cc_veiculo "$(jq -cn --arg p "$placa" --arg m "$modelo" --arg a "$ano" --arg c "$cor" \
		--arg d "$did" --arg crlv "$crlv" '{function: "CriarVeiculo", Args: [$p, $m, $a, $c, $d, $crlv]}')" >/dev/null
	detail "$placa ($modelo $ano $cor): $proprietario com $crlv"
}

# Uso: em_paralelo <funcao> <csv>  (uma linha de dados por chamada; falha se alguma falhar)
em_paralelo() {
	tail -n +2 "$2" | tr -d '\r' | grep -v '^[[:space:]]*$' |
		xargs -d '\n' -r -P "$PARALELO" -I{} bash -c 'source "$PROJETO/relayer/scripts/utils.sh"; '"$1"' "$1"' _ {}
}
export SERVICO INVOCAR PROJETO TMP_CAD
export -f svc data carteira cliente veiculo

infoln "Clientes ($CLIENTES)"
# credenciais ja emitidas, lidas uma vez por fase
svc GET /emitidas >"$TMP_CAD/emitidas.json"
em_paralelo cliente "$CLIENTES"
# a conta de cada cliente na XRPLEVM e o endereco do DID
XRPLEVM_RPC="$XRPLEVM_RPC" "$PROJETO/xrplevm/scripts/financiar_carteiras.sh" $(tail -n +2 "$CLIENTES" | cut -d, -f1)

infoln "Veiculos ($VEICULOS)"
svc GET /emitidas >"$TMP_CAD/emitidas.json"
em_paralelo veiculo "$VEICULOS"

successln "Cadastro inicial feito: $(($(wc -l <"$CLIENTES") - 1)) clientes e $(($(wc -l <"$VEICULOS") - 1)) veiculos."
