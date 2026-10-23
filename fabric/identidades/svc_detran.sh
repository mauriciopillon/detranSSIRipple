#!/bin/bash
# Copyright (c) 2026 Rian Carlos Valcanaia - Licensed under MIT License

# Registra e matricula a identidade do servico do Detran (svc-detran) na ca-detran.
# O certificado sai com o atributo papel=detran (ecert), exigido pelos chaincodes
# (processo.ExigirDetran) para as funcoes de escrita.
# Precisa da rede no ar (make up-fabric). Pode rodar mais de uma vez: se a identidade
# ja estiver registrada, so refaz a matricula.
# Uso: ./svc_detran.sh

set -e

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
FABRIC_DIR=$(cd "$SCRIPT_DIR/.." && pwd)
ORG_DIR="$FABRIC_DIR/network/DetranNetwork/organizations/peerOrganizations/Detran.detran.com"

CA_URL="localhost:7011"
CA_NAME="ca-detran"
NOME="svc-detran"
SEGREDO="${SVC_DETRAN_SECRET:-svc-detranpw}"
MSP_DIR="$ORG_DIR/users/${NOME}@Detran.detran.com/msp"

source "$FABRIC_DIR/scripts/utils.sh"
export PATH="$FABRIC_DIR/bin:$PATH"

command -v fabric-ca-client >/dev/null || {
    errorln "'fabric-ca-client' nao encontrado em $FABRIC_DIR/bin."
    exit 1
}

# registrador: admin bootstrap da ca-detran, matriculado pelo register_enroll.sh
export FABRIC_CA_CLIENT_HOME="$FABRIC_DIR/network/DetranNetwork/organizations/fabric-ca/Detran/client"
if [ ! -f "$FABRIC_CA_CLIENT_HOME/msp/signcerts/cert.pem" ]; then
    errorln "Admin da ca-detran nao encontrado. Suba a rede antes (make up-fabric)."
    exit 1
fi

# registro: tipo client, atributo papel=detran incluido por padrao no certificado
if fabric-ca-client identity list --id "$NOME" --caname "$CA_NAME" -u "http://$CA_URL" >/dev/null 2>&1; then
    infoln "Identidade $NOME ja registrada, refazendo so a matricula"
else
    infoln "Registrando $NOME na $CA_NAME"
    fabric-ca-client register --caname "$CA_NAME" -u "http://$CA_URL" \
        --id.name "$NOME" --id.secret "$SEGREDO" --id.type client \
        --id.attrs "papel=detran:ecert"
fi

# matricula: gera chave e certificado no padrao de pastas users/ da org
infoln "Matriculando $NOME em $MSP_DIR"
rm -rf "$MSP_DIR"
fabric-ca-client enroll -u "http://${NOME}:${SEGREDO}@${CA_URL}" \
    --caname "$CA_NAME" -M "$MSP_DIR"

# NodeOUs: mesmo config.yaml da MSP da org (OU client reconhecida pelo peer)
cp "$ORG_DIR/msp/config.yaml" "$MSP_DIR/config.yaml"

# confere se o atributo entrou no certificado
if openssl x509 -in "$MSP_DIR/signcerts/cert.pem" -noout -text | grep -q '"papel":"detran"'; then
    successln "Certificado de $NOME com papel=detran em $MSP_DIR"
else
    errorln "Atributo papel=detran ausente no certificado de $NOME"
    exit 1
fi
