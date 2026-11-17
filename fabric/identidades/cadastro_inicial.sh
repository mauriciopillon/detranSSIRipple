#!/usr/bin/env bash
# Copyright (c) 2026 Rian Carlos Valcanaia - Licensed under MIT License
#
# Cadastro inicial: clientes e veiculos que ja existem antes da AuthN/Z.
#   clientes.csv -> carteira no servico de credenciais e CNH emitida pelo Detran
#   veiculos.csv -> CRLV emitida ao proprietario e CriarVeiculo no cc_veiculo
#   XRPLEVM no ar -> os clientes recebem saldo na conta dos seus DIDs
# Pode rodar de novo: pula o veiculo ja cadastrado e a credencial ja emitida.
# A carteira de um cliente que existe mas nao tem CNH nesta rede (sobrou de uma
# rede anterior) e recriada, porque as credenciais antigas nao provam mais.
# Uso (depois de make configurar-processo e make up-servico):
#   ./cadastro_inicial.sh [clientes.csv] [veiculos.csv]

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJETO="$(cd "$SCRIPT_DIR/../.." && pwd)"
source "$PROJETO/relayer/scripts/utils.sh"

INVOCAR="$SCRIPT_DIR/invocar.sh"
DADOS="$PROJETO/fabric/dados_iniciais"
CLIENTES="${1:-$DADOS/clientes.csv}"
VEICULOS="${2:-$DADOS/veiculos.csv}"
SERVICO="${SERVICO:-http://127.0.0.1:8080}"
CARTEIRAS_DIR="$PROJETO/credenciais/dados/carteiras"
export FABRIC_LOGGING_SPEC=ERROR

# Uso: svc <metodo> <caminho> [json]
svc() {
	curl -sf -X "$1" "$SERVICO$2" -H 'Content-Type: application/json' ${3:+-d "$3"}
}

# AAAA-MM-DD -> AAAAMMDD (formato das credenciais)
data() {
	echo "${1//-/}"
}

if [[ "$(svc GET /saude | jq -r .ok 2>/dev/null)" != "true" ]]; then
	errorln "Servico de credenciais fora do ar em $SERVICO: rode make up-servico"
	exit 1
fi
svc GET /artefatos >/dev/null || {
	errorln "Artefatos do Detran nao publicados nesta rede: rode make configurar-processo"
	exit 1
}

infoln "Clientes ($CLIENTES)"
while IFS=, read -r nome categoria validade; do
	[[ -z "$nome" ]] && continue
	emitidas="$(svc GET /emitidas)"
	tem_cnh="$(jq -r --arg c "$nome" '[.[] | select(.tipo == "CNH" and .carteira == $c and (.revogada | not))] | length' <<<"$emitidas")"
	if [[ -f "$CARTEIRAS_DIR/$nome.json" && "$tem_cnh" == "0" ]]; then
		detail "$nome: carteira sem CNH nesta rede, recriada"
		rm -f "$CARTEIRAS_DIR/$nome.json"
	fi
	if [[ ! -f "$CARTEIRAS_DIR/$nome.json" ]]; then
		svc POST /carteiras "$(jq -cn --arg n "$nome" '{nome: $n}')" >/dev/null
		tem_cnh=0
	fi
	did="$(svc GET /carteiras | jq -r --arg n "$nome" '.[] | select(.nome == $n) | .did')"
	if [[ "$tem_cnh" == "0" ]]; then
		cnh="$(svc POST /emitir "$(jq -cn --arg c "$nome" --arg cat "$categoria" --arg v "$(data "$validade")" \
			'{tipo: "CNH", carteira: $c, valores: {categoria: $cat, validade: $v}}')" | jq -r .id)"
		detail "$nome ($did): $cnh categoria $categoria"
	else
		detail "$nome ($did): CNH ja emitida"
	fi
done < <(tail -n +2 "$CLIENTES")

infoln "Veiculos ($VEICULOS)"
while IFS=, read -r placa modelo ano cor proprietario validade; do
	[[ -z "$placa" ]] && continue
	if "$INVOCAR" svc-detran cc_veiculo "{\"function\":\"GetVeiculo\",\"Args\":[\"$placa\"]}" query >/dev/null 2>&1; then
		detail "$placa: ja cadastrado"
		continue
	fi
	did="$(svc GET /carteiras | jq -r --arg n "$proprietario" '.[] | select(.nome == $n) | .did')"
	if [[ -z "$did" ]]; then
		errorln "$placa: proprietario $proprietario nao esta nos clientes"
		exit 1
	fi
	# CRLV ja emitida ao proprietario numa execucao interrompida e reaproveitada
	crlv="$(svc GET /emitidas | jq -r --arg c "$proprietario" --arg p "$placa" \
		'[.[] | select(.tipo == "CRLV" and .carteira == $c and .valores.placa == $p and (.revogada | not))][0].id // empty')"
	if [[ -z "$crlv" ]]; then
		crlv="$(svc POST /emitir "$(jq -cn --arg c "$proprietario" --arg p "$placa" --arg v "$(data "$validade")" \
			'{tipo: "CRLV", carteira: $c, valores: {placa: $p, validade: $v}}')" | jq -r .id)"
	fi
	"$INVOCAR" svc-detran cc_veiculo "$(jq -cn --arg p "$placa" --arg m "$modelo" --arg a "$ano" --arg c "$cor" \
		--arg d "$did" --arg crlv "$crlv" '{function: "CriarVeiculo", Args: [$p, $m, $a, $c, $d, $crlv]}')" >/dev/null
	detail "$placa ($modelo $ano $cor): $proprietario com $crlv"
done < <(tail -n +2 "$VEICULOS")

# a conta de cada cliente na XRPLEVM e o endereco do DID; sem a XRPLEVM no ar,
# o saldo fica para o make financiar-carteiras
if cast chain-id --rpc-url "${XRPLEVM_RPC:-http://127.0.0.1:8545}" >/dev/null 2>&1; then
	"$PROJETO/xrplevm/scripts/financiar_carteiras.sh" $(tail -n +2 "$CLIENTES" | cut -d, -f1)
else
	detail "XRPLEVM fora do ar: clientes sem saldo (make up-xrplevm financiar-carteiras)"
fi

successln "Cadastro inicial feito: $(($(wc -l <"$CLIENTES") - 1)) clientes e $(($(wc -l <"$VEICULOS") - 1)) veiculos."
