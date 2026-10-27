#!/usr/bin/env bash
# Funções auxiliares de log colorido.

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
