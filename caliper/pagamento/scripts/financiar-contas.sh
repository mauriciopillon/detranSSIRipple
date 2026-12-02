#!/usr/bin/env bash
# Preparacao explicita. Envia XRP da Alice de desenvolvimento para o pool.
# Nao faz parte da medicao e nunca e chamado automaticamente pelo benchmark.
set -euo pipefail
PROJETO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
POOL="$PROJETO/caliper/pagamento/.runtime/payment-accounts.json"
CONTAS="$PROJETO/src_codes/xrplevm-module/config/user-accounts.json"
PARAMETROS="$PROJETO/caliper/pagamento/test-params.json"
# na baia, o RPC da outra maquina (caliper/Makefile, HOST_XRPLEVM)
XRPLEVM_RPC=${CALIPER_XRPLEVM_RPC:-$(jq -er '.configs.rpcUrl | select(type == "string" and length > 0)' "$PARAMETROS")}
SALDO_ALVO=$(jq -er '.configs.initialBalanceXrp | select(type == "string" and test("^[0-9]+(\\.[0-9]{1,18})?$"))' "$PARAMETROS")
ALVO=$(cast to-wei "$SALDO_ALVO")
jq -e '.senders | length > 0' "$POOL" >/dev/null
# Nunca imprimir chave privada ou ativar xtrace neste trecho.
set +x
CHAVE=$(jq -er '.accounts[] | select(.name == "alice") | .private_key' "$CONTAS")
while read -r ENDERECO; do
  [[ "$ENDERECO" =~ ^0x[0-9a-fA-F]{40}$ ]] || { echo "Endereco invalido no pool." >&2; exit 1; }
  SALDO=$(cast balance "$ENDERECO" --rpc-url "$XRPLEVM_RPC")
  FALTA=$(python3 -c 'import sys; print(max(0,int(sys.argv[1])-int(sys.argv[2])))' "$ALVO" "$SALDO")
  if [[ "$FALTA" != 0 ]]; then
    cast send "$ENDERECO" --value "$FALTA" --private-key "$CHAVE" \
      --rpc-url "$XRPLEVM_RPC" --legacy >/dev/null
  fi
  echo "Conta preparada: $ENDERECO"
done < <(jq -er '.senders[].address' "$POOL")
