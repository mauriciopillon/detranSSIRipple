#!/usr/bin/env bash
# Altera somente uma chave da secao TOML indicada, exigindo que ela exista.
ajustar_toml() {
  local arquivo="$1" secao="$2" chave="$3" valor="$4" temporario
  temporario=$(mktemp "${arquivo}.XXXXXX")
  if ! awk -v secao="[$secao]" -v chave="$chave" -v valor="$valor" '
    /^\[/ { atual = $0 }
    atual == secao && $0 ~ "^[[:space:]]*" chave "[[:space:]]*=" {
      $0 = chave " = " valor; encontrado = 1
    }
    { print }
    END { if (!encontrado) exit 1 }
  ' "$arquivo" > "$temporario"; then
    rm -f "$temporario"
    echo "Configuracao TOML ausente: [$secao] $chave em $arquivo" >&2
    return 1
  fi
  mv "$temporario" "$arquivo"
}
