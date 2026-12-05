#!/usr/bin/env bash
# Emissao, provas e revogacao na indy_besu:
#   artefatos do Detran -> carteiras do vendedor e do comprador -> CNH e CRLV ->
#   provas do fluxo aceitas -> recusas (placa, adulteracao, nonce, vencida) ->
#   revogacao da CRLV -> prova antiga e estado antigo recusados -> CNH segue valida
# Uso: ./teste_emissao.sh   (indy_besu no ar; make build-credenciais antes)

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/../../../relayer/scripts/utils.sh"

BIN="${BIN:-$SCRIPT_DIR/../../target/release}"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
SUFIXO="$(date +%H%M%S)"
VENDEDOR="vendedor-$SUFIXO"
COMPRADOR="comprador-$SUFIXO"
VENCIDO="vencido-$SUFIXO"
PLACA="${PLACA:-T20$SUFIXO}"
FALHAS=0

# Uso: confere <descricao> <obtido> <esperado>
confere() {
	if [[ "$2" == "$3" ]]; then
		successln "$1: $2"
	else
		errorln "$1: esperado '$3', obtido '$2'"
		FALHAS=$((FALHAS + 1))
	fi
}

# veredito do verificador: "true" ou o motivo da recusa
# Uso: veredito <pedido> <prova>
veredito() {
	"$BIN/detran" verificar "$1" "$2" | jq -r 'if .valida then "true" else .motivo end' || true
}

# erro da carteira ao provar (vazio se provou)
# Uso: nao_prova <carteira> <pedido>
nao_prova() {
	"$BIN/carteira" provar "$1" "$2" "$TMP/descartada.json" 2>&1 >/dev/null | sed 's/^erro: //' || true
}

infoln "Artefatos do Detran"
"$BIN/detran" artefatos | sed -n 1p

infoln "Carteiras e emissao (placa $PLACA)"
for c in "$VENDEDOR" "$COMPRADOR" "$VENCIDO"; do "$BIN/carteira" nova "$c"; done
"$BIN/detran" emitir CNH "$VENDEDOR" categoria=B validade=20310101
"$BIN/detran" emitir CRLV "$VENDEDOR" placa="$PLACA" validade=20271231
"$BIN/detran" emitir CNH "$COMPRADOR" categoria=AB validade=20300615
"$BIN/detran" emitir CNH "$VENCIDO" categoria=B validade=20200101
DID_VENDEDOR="$("$BIN/carteira" mostrar "$VENDEDOR" | jq -r .did)"
DID_COMPRADOR="$("$BIN/carteira" mostrar "$COMPRADOR" | jq -r .did)"
INDICE_CRLV="$("$BIN/carteira" mostrar "$VENDEDOR" | jq -r '.credenciais[] | select(.tipo == "CRLV") | .indice')"

infoln "Provas do fluxo"
"$BIN/detran" pedido vendedor "$PLACA" >"$TMP/pv.json"
"$BIN/carteira" provar "$VENDEDOR" "$TMP/pv.json" "$TMP/prova_v.json"
confere "prova do vendedor" "$(veredito "$TMP/pv.json" "$TMP/prova_v.json")" "true"
REVELADO="$("$BIN/detran" verificar "$TMP/pv.json" "$TMP/prova_v.json" | jq -c .revelados)"
confere "DID na CNH" "$(jq -r .cnh.did_titular <<<"$REVELADO")" "$DID_VENDEDOR"
confere "DID na CRLV" "$(jq -r .crlv.did_titular <<<"$REVELADO")" "$DID_VENDEDOR"
confere "placa" "$(jq -r .crlv.placa <<<"$REVELADO")" "$PLACA"
"$BIN/detran" pedido comprador "$PLACA" >"$TMP/pc.json"
"$BIN/carteira" provar "$COMPRADOR" "$TMP/pc.json" "$TMP/prova_c.json"
confere "prova do comprador" "$(veredito "$TMP/pc.json" "$TMP/prova_c.json")" "true"
confere "DID do comprador" "$("$BIN/detran" verificar "$TMP/pc.json" "$TMP/prova_c.json" | jq -r .revelados.cnh.did_titular)" "$DID_COMPRADOR"

infoln "Recusas"
"$BIN/detran" pedido vendedor "OUT0R00" >"$TMP/px.json"
confere "outra placa" "$(nao_prova "$VENDEDOR" "$TMP/px.json")" \
	"nenhuma credencial valida e nao revogada da carteira atende ao item crlv do pedido"
confere "comprador sem CRLV" "$(nao_prova "$COMPRADOR" "$TMP/pv.json")" \
	"nenhuma credencial valida e nao revogada da carteira atende ao item crlv do pedido"
confere "CNH vencida" "$(nao_prova "$VENCIDO" "$TMP/pc.json")" \
	"nenhuma credencial valida e nao revogada da carteira atende ao item cnh_validade do pedido"
jq '.requested_proof.revealed_attr_groups.crlv.values.placa.raw = "ZZZ0Z00"' "$TMP/prova_v.json" >"$TMP/adulterada.json"
confere "placa adulterada" "$(veredito "$TMP/pv.json" "$TMP/adulterada.json")" \
	"valor revelado de placa em crlv nao corresponde ao assinado"
"$BIN/detran" pedido vendedor "$PLACA" >"$TMP/pv_novo.json"
confere "prova reaproveitada em outro pedido" "$(veredito "$TMP/pv_novo.json" "$TMP/prova_v.json")" \
	"prova criptografica invalida"

infoln "Revogacao da CRLV $INDICE_CRLV"
ANTES="$(date +%s)"
sleep 2
"$BIN/detran" revogar CRLV "$INDICE_CRLV"
confere "prova anterior a revogacao" "$(veredito "$TMP/pv.json" "$TMP/prova_v.json" | cut -d' ' -f1-4)" \
	"estado de revogacao desatualizado"
"$BIN/detran" pedido vendedor "$PLACA" >"$TMP/pv2.json"
confere "carteira com a CRLV revogada" "$(nao_prova "$VENDEDOR" "$TMP/pv2.json")" \
	"nenhuma credencial valida e nao revogada da carteira atende ao item crlv do pedido"
# a carteira tenta provar com o estado de antes da revogacao
jq ".non_revoked.to = $ANTES" "$TMP/pv2.json" >"$TMP/pv2_antigo.json"
"$BIN/carteira" provar "$VENDEDOR" "$TMP/pv2_antigo.json" "$TMP/prova_antiga.json"
confere "estado anterior a revogacao" "$(veredito "$TMP/pv2.json" "$TMP/prova_antiga.json" | cut -d' ' -f1-4)" \
	"estado de revogacao desatualizado"
"$BIN/detran" pedido comprador "$PLACA" >"$TMP/pc2.json"
"$BIN/carteira" provar "$VENDEDOR" "$TMP/pc2.json" "$TMP/prova_cnh.json"
confere "CNH do vendedor depois da revogacao da CRLV" "$(veredito "$TMP/pc2.json" "$TMP/prova_cnh.json")" "true"

if ((FALHAS > 0)); then
	errorln "$FALHAS verificacao(oes) falharam"
	exit 1
fi
successln "Emissao, provas e revogacao conferem."
