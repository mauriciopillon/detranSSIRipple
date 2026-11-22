#!/bin/bash
# Copyright (c) 2026 Rian Carlos Valcanaia - Licensed under MIT License

# Script responsável por criar a rede Docker e iniciar os containers das Autoridades Certificadoras (CAs), além de corrigir permissões de pastas geradas pelo Docker.

source $(dirname "$0")/utils.sh

# define o diretório 'network' caso não tenha sido injetado pelo Python
if [ -z "$NETWORK_DIR" ]; then
    NETWORK_DIR="$(cd "$(dirname "$0")/../network" && pwd)"
fi

COMPOSE_FILE="${COMPOSE_FILE:-$NETWORK_DIR/compose/compose-ca.yaml}"

# verificacao de seguranca
if [ ! -f "$COMPOSE_FILE" ]; then
    errorln "Arquivo não encontrado: $COMPOSE_FILE"
    exit 1
fi

# cria a docker network do zero: bridge padrao, ou macvlan quando NETWORK_MACVLAN_PARENT
# estiver definido (via orquestrador) - containers ganham IP real na subnet do host,
# atras da interface 'parent' ja existente (real ou dummy), sem publish/NAT de portas.
create_docker_network() {
    if [ -n "${NETWORK_MACVLAN_PARENT:-}" ]; then
        infoln "Criando network macvlan $DOCKER_NET (parent: $NETWORK_MACVLAN_PARENT, subnet: $NETWORK_SUBNET, gateway: $NETWORK_MACVLAN_GATEWAY)"
        docker network create -d macvlan \
            --subnet "$NETWORK_SUBNET" \
            --gateway "$NETWORK_MACVLAN_GATEWAY" \
            -o parent="$NETWORK_MACVLAN_PARENT" \
            "$DOCKER_NET"
    else
        docker network create ${NETWORK_SUBNET:+--subnet "$NETWORK_SUBNET"} "$DOCKER_NET"
    fi
}

# criar a network, como este eh o primeiro docker-compose criamos aqui mesmo
NETWORK_BASE=${NETWORK_NAME:-$(yq -r '.network.name' "$NETWORK_DIR/../project_config/network.yaml")}
DOCKER_NET="${NETWORK_BASE}_net"

# NETWORK_SUBNET fixa a sub-rede -> IPs estáticos.
if docker network inspect "$DOCKER_NET" >/dev/null 2>&1; then
    CUR_SUBNET=$(docker network inspect "$DOCKER_NET" --format '{{range .IPAM.Config}}{{.Subnet}}{{end}}')
    if [ -n "${NETWORK_SUBNET:-}" ] && [ "$CUR_SUBNET" != "$NETWORK_SUBNET" ]; then
        infoln "Recriando a network $DOCKER_NET (subnet $CUR_SUBNET -> $NETWORK_SUBNET)"
        docker network rm "$DOCKER_NET" >/dev/null 2>&1 || true
        create_docker_network
    else
        infoln "Network $DOCKER_NET já existe (subnet: ${CUR_SUBNET:-auto})"
    fi
else
    infoln "Criando a network $DOCKER_NET${NETWORK_SUBNET:+ (subnet $NETWORK_SUBNET)}"
    create_docker_network
fi

# executa o docker compose
infoln "Subindo containers..."
docker-compose -f "$COMPOSE_FILE" -p "${NETWORK_BASE}_ca" up -d

if [ $? -ne 0 ]; then
    errorln "Falha ao executar docker-compose up."
    exit 1
fi

# verifica se os containers estao rodando
sleep 3

USER_ID=$(id -u)
GROUP_ID=$(id -g)

# roda um container Alpine que monta a pasta network e muda o dono
docker run --rm -v "$NETWORK_DIR":/data alpine:3.24.0 chown -R $USER_ID:$GROUP_ID /data
if [ $? -eq 0 ]; then
    successln "Permissões corrigidas com sucesso."
else
    warnln "Falha ao corrigir permissões automaticamente. Talvez precise de sudo manual."
fi


if docker ps --format '{{.Names}} {{.Image}}' | grep -q "fabric-ca"; then
    successln "--- CAs Iniciadas com Sucesso ---"
    docker ps --format "table {{.Names}}\t{{.Status}}\t{{.Ports}}" | grep "ca-" 
else
    warnln "Aviso: O docker-compose retornou sucesso, mas não encontrei containers 'fabric-ca' rodando."
    warnln "Verifique os logs com: docker-compose -f $COMPOSE_FILE logs"
fi