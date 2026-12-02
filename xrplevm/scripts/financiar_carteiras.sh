#!/usr/bin/env bash
# Financia as carteiras do servico de credenciais na XRPLEVM

# Uso (depois de make up-xrplevm e make up-servico):
#   ./financiar_carteiras.sh [carteira ...]   (sem nomes: todas as carteiras)

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJETO="$(cd "$SCRIPT_DIR/../.." && pwd)"
source "$PROJETO/relayer/scripts/utils.sh"

XRPLEVM_RPC="${XRPLEVM_RPC:-http://127.0.0.1:8545}"
CONTAS="${CONTAS:-$PROJETO/src_codes/xrplevm-module/config/user-accounts.json}"
# carteiras pelo servico de credenciais (na baia, a maquina da Indy)
SERVICO="${SERVICO:-http://127.0.0.1:8080}"
SALDO_XRP="${SALDO_XRP:-100000}"

if ! cast chain-id --rpc-url "$XRPLEVM_RPC" >/dev/null 2>&1; then
	errorln "XRPLEVM fora do ar em $XRPLEVM_RPC: rode make up-xrplevm"
	exit 1
fi
CHAVE_ALICE="$(jq -r '.accounts[] | select(.name == "alice") | .private_key' "$CONTAS")"
ALVO="$(cast to-wei "$SALDO_XRP")"
if ! CARTEIRAS="$(curl -sf "$SERVICO/carteiras")"; then
	errorln "Servico de credenciais fora do ar em $SERVICO: rode make up-servico"
	exit 1
fi

if (($# == 0)); then
	set -- $(jq -r '.[].nome' <<<"$CARTEIRAS" | sort)
fi
infoln "Financiando $# carteira(s) na XRPLEVM ate $SALDO_XRP XRP"
for nome in "$@"; do
	# a conta na XRPLEVM e o endereco do did:ethr (campo conta do servico)
	conta="$(jq -r --arg n "$nome" '.[] | select(.nome == $n) | .conta // empty' <<<"$CARTEIRAS")"
	if [[ -z "$conta" ]]; then
		errorln "Carteira $nome nao encontrada no servico em $SERVICO"
		exit 1
	fi
	saldo="$(cast balance "$conta" --rpc-url "$XRPLEVM_RPC")"
	falta="$(python3 -c "import sys; print(max(0, int(sys.argv[1]) - int(sys.argv[2])))" "$ALVO" "$saldo")"
	if [[ "$falta" == "0" ]]; then
		detail "$nome ($conta): ja tem $(cast from-wei "$saldo") XRP"
		continue
	fi
	cast send "$conta" --value "$falta" --private-key "$CHAVE_ALICE" --rpc-url "$XRPLEVM_RPC" --legacy >/dev/null
	detail "$nome ($conta): +$(cast from-wei "$falta") XRP"
done
successln "Carteiras financiadas na XRPLEVM."
