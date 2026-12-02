#!/usr/bin/env bash
# Funcoes auxiliares dos scripts do relayer 

RED="\033[0;31m"
GREEN="\033[0;32m"
YELLOW="\033[1;33m"
BLUE="\033[0;34m"
CYAN="\033[0;36m"
RESET="\033[0m"

infoln() {
	echo -e "${BLUE}[INFO] --- $1 ---${RESET}"
}

detail() {
	echo -e "  ${CYAN}→ $1${RESET}"
}

successln() {
	echo -e "${GREEN}[SUCESSO] [OK] $1${RESET}"
}

errorln() {
	echo -e "${RED}[ERRO] [X] $1${RESET}"
}

warnln() {
	echo -e "${YELLOW}[AVISO] [!] $1${RESET}"
}

# Tenta executar um comando novamente ate atingir o numero maximo de tentativas
# Uso: retry 5 comando arg1 arg2
retry() {
	local -i max_attempts="$1"
	local -i attempt=1

	shift

	until "$@"; do
		if (( attempt == max_attempts )); then
			errorln "Falhou apos $attempt tentativas: $*"
			return 1
		fi

		warnln "Tentativa $attempt falhou. Tentando novamente em ${attempt}s..."
		sleep "$attempt"

		(( attempt++ ))
	done
}

# Registra no home do relayer so os configs das chains do par 
# Uso: add_pair_chains <pasta dos configs> <nome do config>... (arquivo <nome>.json;
# o chain-id vem de dentro do arquivo)
add_pair_chains() {
	local src="$1" dir id
	shift
	dir="$(mktemp -d)"
	for id in "$@"; do
		cp "$src/$id.json" "$dir/"
	done
    
	if [[ -n "${FABRIC_ARTIFACTS:-}" ]]; then
		sed -i "s|\${FABRIC_ARTIFACTS}|$FABRIC_ARTIFACTS|g" "$dir"/*.json
	fi
	# RPCs das outras chains: esta maquina por padrao, o IP da outra na baia
	sed -i -e "s|\${INDY_RPC}|${INDY_RPC:-http://localhost:8645}|g" \
		-e "s|\${XRPLEVM_COMET}|${XRPLEVM_COMET:-http://localhost:26657}|g" "$dir"/*.json
	"${RLY[@]}" chains add-dir "$dir"
	rm -rf "$dir"
}
