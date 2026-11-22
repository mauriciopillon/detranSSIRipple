#!/bin/bash
# Copyright (c) 2026 Rian Carlos Valcanaia - Licensed under MIT License

# Contém funções auxiliares em shell script para exibição de mensagens coloridas e remoção segura de arquivos.

# Cores ANSI
RED="\033[0;31m"
GREEN="\033[0;32m"
YELLOW="\033[1;33m"
BLUE="\033[0;34m"
CYAN="\033[0;36m"
RESET="\033[0m"

headerln() {
    echo -e "${BLUE}[INFO] === ${1^^} ===${RESET}"
}

infoln() {
    echo -e "${BLUE}[INFO] --- $1 ---${RESET}"
}

successln() {
    echo -e "${GREEN}[SUCESSO] [✓] $1${RESET}"
}

errorln() {
    echo -e "${RED}[ERRO] [X] $1${RESET}"
}

warnln() {
    echo -e "${YELLOW}[AVISO] [!] $1${RESET}"
}

remove_if_exists() {
    local file="$1"
    if [ -f "$file" ]; then
        infoln "Removendo $(basename "$file")..."
        rm -f "$file"
        successln "$(basename "$file") removido."
    fi
}

fix_permissions() {
    local target_dir=$1
    USER_ID=$(id -u)
    GROUP_ID=$(id -g)
    infoln "Corrigindo permissões em: $target_dir"
    docker run --rm -v "$target_dir":/data alpine:3.24.0 chown -R $USER_ID:$GROUP_ID /data
}