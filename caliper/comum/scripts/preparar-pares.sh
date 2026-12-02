#!/usr/bin/env bash
# Preparacao fora da medicao: N pares vendedor/comprador livres para um cenario.
# Uso: preparar-pares.sh <cenario> <N>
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

# Confere cada par selecionado no ledger; grava DIDs ou marca como usado.
conferir() {
  local consumidos=0 indice placa vendedor comprador did_v did_c veiculo carteiras
  carteiras="$(curl -sf "$SERVICO/carteiras")" || { echo "Servico fora do ar em $SERVICO." >&2; exit 1; }
  while read -r indice placa vendedor comprador; do
    did_v="$(jq -r --arg n "$vendedor" '.[] | select(.nome == $n) | .did' <<<"$carteiras")"
    did_c="$(jq -r --arg n "$comprador" '.[] | select(.nome == $n) | .did' <<<"$carteiras")"
    veiculo="$("$INVOCAR" svc-detran cc_veiculo "{\"function\":\"GetVeiculo\",\"Args\":[\"$placa\"]}" query)"
    if [[ "$(jq -r '.didProprietario' <<<"$veiculo")" == "$did_v" &&
      -z "$(jq -r '.pedidoAbertoID // ""' <<<"$veiculo")" ]]; then
      jq --argjson i "$indice" --arg v "$did_v" --arg c "$did_c" \
        '(.pares[] | select(.indice == $i)) |= (.vendedor.did = $v | .comprador.did = $c)' \
        "$ESTADO" >"$TMP/estado"
    else
      jq --argjson i "$indice" '(.pares[] | select(.indice == $i)).estado = "usado"' "$ESTADO" >"$TMP/estado"
      consumidos=$((consumidos + 1))
    fi
    mv "$TMP/estado" "$ESTADO"
  done < <(jq -r --argjson n "$N" "$SELECAO"' |
    "\(.indice) \(.placa) \(.vendedor.nome) \(.comprador.nome)"' "$ESTADO")
  return $((consumidos > 0))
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
