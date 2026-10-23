#!/bin/bash
# Copyright (c) 2026 Rian Carlos Valcanaia - Licensed under MIT License

# Invoca (ou consulta) um chaincode do detran-channel com uma identidade escolhida da
# DetranMSP, em vez do Admin fixo do ledger_cli.sh. A identidade e a pasta
# users/<usuario>@Detran.detran.com (ex.: svc-detran, Admin).
# Uso: ./invocar.sh <usuario> <chaincode> '<json payload>' [query]
# Ex.: ./invocar.sh svc-detran cc_veiculo '{"function":"GetVeiculo","Args":["ABC1D23"]}' query

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
FABRIC_DIR=$(cd "$SCRIPT_DIR/.." && pwd)

USUARIO=$1
CC=$2
PAYLOAD=$3
MODO=${4:-invoke}
CANAL="detran-channel"

if [ -z "$USUARIO" ] || [ -z "$CC" ] || [ -z "$PAYLOAD" ]; then
    echo "Uso: $0 <usuario> <chaincode> '<json payload>' [query]"
    exit 1
fi

# ambiente do peer0 da Detran; depois troca a MSP pela do usuario
source "$FABRIC_DIR/scripts/set_env.sh" Detran peer0 >/dev/null || exit 1
export CORE_PEER_MSPCONFIGPATH="$NETWORK_DIR/organizations/peerOrganizations/Detran.${DOMAIN}/users/${USUARIO}@Detran.${DOMAIN}/msp"
if [ ! -d "$CORE_PEER_MSPCONFIGPATH" ]; then
    echo "Identidade nao encontrada: $CORE_PEER_MSPCONFIGPATH"
    exit 1
fi

if [ "$MODO" = "query" ]; then
    peer chaincode query -C "$CANAL" -n "$CC" -c "$PAYLOAD"
    exit $?
fi

ORDERER_PORT=$(jq -r '.orderers[0].port' "$CONTEXT_FILE")
ORDERER_NAME=$(jq -r '.orderers[0].name' "$CONTEXT_FILE")
ORDERER_CA="$NETWORK_DIR/organizations/ordererOrganizations/${DOMAIN}/orderers/${ORDERER_NAME}.${DOMAIN}/tls/ca.crt"

# --waitForEvent: so retorna depois do commit, para a proxima chamada ja ver o estado
peer chaincode invoke \
    -o localhost:${ORDERER_PORT} \
    --ordererTLSHostnameOverride ${ORDERER_NAME}.${DOMAIN} \
    --tls --cafile "$ORDERER_CA" \
    -C "$CANAL" -n "$CC" \
    --peerAddresses "$CORE_PEER_ADDRESS" --tlsRootCertFiles "$CORE_PEER_TLS_ROOTCERT_FILE" \
    --waitForEvent \
    -c "$PAYLOAD"
