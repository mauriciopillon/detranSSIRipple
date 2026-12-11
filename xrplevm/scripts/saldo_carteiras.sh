#!/usr/bin/env bash
# Saldo na XRPLEVM das carteiras do servico de credenciais (so leitura)

# Uso (depois de make up-xrplevm e make up-servico):
#   ./saldo_carteiras.sh [carteira ...]   (sem nomes: todas as carteiras)

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJETO="$(cd "$SCRIPT_DIR/../.." && pwd)"
source "$PROJETO/relayer/scripts/utils.sh"

XRPLEVM_RPC="${XRPLEVM_RPC:-http://127.0.0.1:8545}"
# carteiras pelo servico de credenciais (na baia, a maquina da Indy)
SERVICO="${SERVICO:-http://127.0.0.1:8080}"

if ! cast chain-id --rpc-url "$XRPLEVM_RPC" >/dev/null 2>&1; then
	errorln "XRPLEVM fora do ar em $XRPLEVM_RPC: rode make up-xrplevm"
	exit 1
fi
if ! curl -sf "$SERVICO/saude" >/dev/null; then
	errorln "Servico de credenciais fora do ar em $SERVICO: rode make up-servico"
	exit 1
fi

if (($# == 0)); then
	set -- $(curl -sf "$SERVICO/carteiras" | jq -r '.[].nome' | sort)
	if (($# == 0)); then
		infoln "Nenhuma carteira no servico em $SERVICO"
		exit 0
	fi
fi

# conta na XRPLEVM de uma carteira: o endereco do did:ethr (campo conta do servico)
faltando=0
printf '%-20s %-42s %s\n' CARTEIRA CONTA "SALDO (XRP)"
for nome in "$@"; do
	conta="$(curl -sf "$SERVICO/carteiras/$nome" | jq -r '.conta // empty')" || conta=""
	if [[ -z "$conta" ]]; then
		printf '%-20s %-42s %s\n' "$nome" "-" "carteira nao encontrada"
		faltando=1
		continue
	fi
	# sem os zeros finais das 18 casas: 100000.000... -> 100000, 12.500... -> 12.5
	saldo="$(cast balance --ether "$conta" --rpc-url "$XRPLEVM_RPC" | sed -E 's/(\.[0-9]*[1-9])0+$/\1/; s/\.0+$//')"
	printf '%-20s %-42s %s\n' "$nome" "$conta" "$saldo"
done
exit "$faltando"
