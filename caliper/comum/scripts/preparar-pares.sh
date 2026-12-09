#!/usr/bin/env bash
# Preparacao fora da medicao: N pares vendedor/comprador livres para um cenario.
# Uso: preparar-pares.sh <cenario> <N>
# PREPARAR_PARALELO: pares conferidos ao mesmo tempo (padrao 8)
#
# Cada par tem carteira e CNH para os dois, saldo na XRPLEVM, e um veiculo do
# vendedor com CRLV, pelo mesmo cadastro_inicial.sh do make up (idempotente).
# Estado em caliper/<cenario>/.runtime/pares.json. Um par so e "livre" se, no
# cc_veiculo, o veiculo e do vendedor e nao tem pedido aberto; o par consumido
# por uma rodada vira "usado" e entra um par novo no lugar. Rodar de novo so
# completa o que falta; numa rede nova o cadastro recria carteiras e veiculos.
set -euo pipefail

CENARIO="${1:?Informe o cenario}"
N="${2:?Informe a quantidade de pares}"
[[ "$CENARIO" =~ ^[a-z][a-z0-9-]*$ && "$CENARIO" != comum ]] || { echo "Cenario invalido." >&2; exit 1; }
[[ "$N" =~ ^[0-9]+$ ]] && ((N >= 1 && N <= 1000)) || { echo "N deve estar entre 1 e 1000." >&2; exit 1; }

CALIPER="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
PROJETO="$(cd "$CALIPER/.." && pwd)"
RUNTIME="$CALIPER/$CENARIO/.runtime"
ESTADO="$RUNTIME/pares.json"
# servico de credenciais (na baia, a maquina da Indy): DIDs das carteiras pela API
SERVICO="${SERVICO:-http://127.0.0.1:8080}"
INVOCAR="$PROJETO/fabric/identidades/invocar.sh"
export FABRIC_LOGGING_SPEC=ERROR
mkdir -p "$RUNTIME"
if ! mkdir "$RUNTIME/run.lock" 2>/dev/null; then
  echo "Preparacao bloqueada: run.lock existe; confira execucoes ativas." >&2
  exit 1
fi
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"; rmdir "$RUNTIME/run.lock"' EXIT

# Placa no padrao Mercosul (LLLNLNN): 3 letras do cenario + indice (ate 26000 por cenario).
PREFIXO="$(tr -cd 'a-z' <<<"$CENARIO" | tr 'a-z' 'A-Z' | cut -c1-3)"
while ((${#PREFIXO} < 3)); do PREFIXO+="X"; done
LETRAS=ABCDEFGHIJKLMNOPQRSTUVWXYZ
placa() {
  local i="$1"
  printf '%s%d%s%02d' "$PREFIXO" $(((i / 2600) % 10)) "${LETRAS:$(((i / 100) % 26)):1}" $((i % 100))
}
VALIDADE="$(date -d '+3 years' +%F)"

[[ -f "$ESTADO" ]] || echo '{"versao":1,"pares":[]}' >"$ESTADO"
jq -e '.versao == 1 and (.pares | type == "array")' "$ESTADO" >/dev/null || {
  echo "Estado invalido em $ESTADO." >&2; exit 1; }

# Acrescenta pares novos ate ter N livres; indices nunca sao reutilizados.
completar() {
  local livres proximo
  livres="$(jq '[.pares[] | select(.estado == "livre")] | length' "$ESTADO")"
  proximo="$(jq '[.pares[].indice] | max // 0' "$ESTADO")"
  while ((livres < N)); do
    proximo=$((proximo + 1))
    ((proximo < 26000)) || { echo "Indices de placa esgotados para $CENARIO." >&2; exit 1; }
    jq --argjson i "$proximo" --arg p "$(placa "$proximo")" \
      --arg v "$(printf 'bench-%s-v%04d' "$CENARIO" "$proximo")" \
      --arg c "$(printf 'bench-%s-c%04d' "$CENARIO" "$proximo")" \
      '.pares += [{indice: $i, placa: $p, vendedor: {nome: $v}, comprador: {nome: $c}, estado: "livre"}]' \
      "$ESTADO" >"$TMP/estado" && mv "$TMP/estado" "$ESTADO"
    livres=$((livres + 1))
  done
}

# Os N primeiros livres (por indice) sao os da rodada; os demais ficam de reserva.
SELECAO='[.pares[] | select(.estado == "livre")] | sort_by(.indice) | .[:$n][]'

# Cadastra (ou confirma) clientes, saldo e veiculos dos pares selecionados.
cadastrar() {
  {
    echo "nome,categoria_cnh,validade_cnh"
    jq -r --arg val "$VALIDADE" --argjson n "$N" "$SELECAO"' |
      "\(.vendedor.nome),B,\($val)", "\(.comprador.nome),B,\($val)"' "$ESTADO"
  } >"$TMP/clientes.csv"
  {
    echo "placa,modelo,ano_fabricacao,cor,proprietario,validade_crlv"
    jq -r --arg val "$VALIDADE" --argjson n "$N" "$SELECAO"' |
      "\(.placa),Bench,2022,Cinza,\(.vendedor.nome),\($val)"' "$ESTADO"
  } >"$TMP/veiculos.csv"
  "$PROJETO/fabric/identidades/cadastro_inicial.sh" "$TMP/clientes.csv" "$TMP/veiculos.csv"
}

# Confere um par no ledger: imprime {indice, v, c, livre} (livre: o veiculo e do
# vendedor e nao tem pedido aberto). Uso: conferir_par <indice> <placa> <vendedor> <comprador>
conferir_par() {
  local did_v did_c veiculo
  did_v="$(curl -sf "$SERVICO/carteiras/$3" | jq -r '.did // empty')" || did_v=""
  did_c="$(curl -sf "$SERVICO/carteiras/$4" | jq -r '.did // empty')" || did_c=""
  # sem o veiculo no ledger o par nao serve (vira usado)
  veiculo="$("$INVOCAR" svc-detran cc_veiculo "{\"function\":\"GetVeiculo\",\"Args\":[\"$2\"]}" query 2>/dev/null)" ||
    veiculo='{}'
  jq -e . >/dev/null 2>&1 <<<"$veiculo" || veiculo='{}'
  jq -cn --argjson i "$1" --arg v "$did_v" --arg c "$did_c" --argjson veic "$veiculo" \
    '{indice: $i, v: $v, c: $c,
      livre: ($v != "" and $veic.didProprietario == $v and (($veic.pedidoAbertoID // "") == ""))}'
}
export -f conferir_par
export SERVICO INVOCAR

# Confere os pares selecionados em paralelo (PREPARAR_PARALELO consultas por vez) e
# grava o estado de uma vez: DIDs nos livres, "usado" nos demais.
conferir() {
  curl -sf "$SERVICO/saude" >/dev/null || { echo "Servico fora do ar em $SERVICO." >&2; exit 1; }
  jq -r --argjson n "$N" "$SELECAO"' | "\(.indice) \(.placa) \(.vendedor.nome) \(.comprador.nome)"' "$ESTADO" |
    xargs -r -L 1 -P "${PREPARAR_PARALELO:-8}" bash -c 'conferir_par "$@"' _ >"$TMP/conferidos"
  jq --slurpfile r "$TMP/conferidos" '
    ($r | map({key: (.indice | tostring), value: .}) | from_entries) as $m
    | .pares |= map(($m[.indice | tostring]) as $x
        | if $x == null then .
          elif $x.livre then .vendedor.did = $x.v | .comprador.did = $x.c
          else .estado = "usado" end)' "$ESTADO" >"$TMP/estado"
  mv "$TMP/estado" "$ESTADO"
  jq -s -e --argjson n "$N" 'length == $n and all(.livre)' "$TMP/conferidos" >/dev/null
}

for _ in 1 2 3; do
  completar
  cadastrar
  if conferir; then
    chmod 600 "$ESTADO"
    echo "Pares prontos para $CENARIO: $N conferidos, $(jq '[.pares[] | select(.estado == "livre")] | length' "$ESTADO") livres ($(jq '[.pares[] | select(.estado == "usado")] | length' "$ESTADO") usados) em $ESTADO"
    exit 0
  fi
done
echo "Pares consumidos durante a preparacao; confira se ha rodada ativa." >&2
exit 1
