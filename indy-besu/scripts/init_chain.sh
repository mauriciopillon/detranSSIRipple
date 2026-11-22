#!/usr/bin/env bash
# Bootstrap da chain Indy-Besu com os contratos Indy (registros de DID,
# schema, CredDef e revogacao) no genesis e N validadores QBFT.
#
# Saida em HOME_DIR:
#   networkFiles/genesis.json  genesis com os validadores no extraData
#   nos/<i>/key, key.pub       chave do validador i
#   static-nodes.json          enodes dos validadores pelos hosts dados
#
# Como usar:
#   NETWORK_NAME=indy_besu \
#   CHAIN_ID=700002 \
#   VALIDADORES_HOSTS="validador-0 validador-1 validador-2 validador-3" \
#   RELAYER_ADDRESS=0x627306090abaB3A6e1400e9345bC60c78a8BEf57 \
#   RELAYER_PRIVATE_KEY=c87509a1c067bbde78beb793e6fa76530b6382a4c0241e5e4a9ec0a0f44dc0d3 \
#   ./init_chain.sh
#
# conta do relayer nao eh gerada em runtime, eh uma chave fixa

set -euo pipefail


# ==============================================================================
# Configuração
# ==============================================================================

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/utils.sh"

# VAR="${VAR:-default}"
BINARY="${BINARY:-besu}"
NETWORK_NAME="${NETWORK_NAME:-indy_besu}"
HOME_DIR="${HOME_DIR:-$SCRIPT_DIR/../testdata/$NETWORK_NAME}"

CHAIN_ID="${CHAIN_ID:-700001}"

# hosts dos validadores, um por no (a quantidade define o count do genesis)
read -r -a VALIDADORES <<<"${VALIDADORES_HOSTS:-$NETWORK_NAME}"
NUM_VALIDADORES="${#VALIDADORES[@]}"

# Consenso QBFT
BLOCK_PERIOD_SECONDS="${BLOCK_PERIOD_SECONDS:-1}"
EPOCH_LENGTH="${EPOCH_LENGTH:-30000}"
REQUEST_TIMEOUT_SECONDS="${REQUEST_TIMEOUT_SECONDS:-4}"

# Conta pré-fundada do relayer, chave fixa de desenvolvimento
RELAYER_ADDRESS="${RELAYER_ADDRESS:?RELAYER_ADDRESS precisa ser definido}"
RELAYER_PRIVATE_KEY="${RELAYER_PRIVATE_KEY:?RELAYER_PRIVATE_KEY precisa ser definido}"
INITIAL_BALANCE="${INITIAL_BALANCE:-90000000000000000000000}"
INDY_CONTRACTS_GENESIS="${INDY_CONTRACTS_GENESIS:-/opt/besu/indy/ContractsGenesis.json}"

NETWORK_FILES_DIR="$HOME_DIR/networkFiles"
NOS_DIR="$HOME_DIR/nos"


# ==============================================================================
# Validação
# ==============================================================================

if ! command -v "$BINARY" >/dev/null 2>&1; then
	errorln "Binário besu não encontrado no PATH: $BINARY"
	exit 1
fi

if ! command -v jq >/dev/null 2>&1; then
	errorln "Binario jq nao encontrado no PATH"
	exit 1
fi

if [[ ! -f "$INDY_CONTRACTS_GENESIS" ]]; then
	errorln "Genesis dos contratos Indy nao encontrado: $INDY_CONTRACTS_GENESIS"
	errorln "Execute primeiro o servico indy-contracts-builder"
	exit 1
fi

if ! jq -e 'type == "object"' "$INDY_CONTRACTS_GENESIS" >/dev/null; then
	errorln "Genesis dos contratos Indy possui formato invalido: $INDY_CONTRACTS_GENESIS"
	exit 1
fi


# ==============================================================================
# Inicialização da chain
# ==============================================================================

infoln "Limpando dados antigos de $NETWORK_NAME em $HOME_DIR..."

detail "Removendo dados antigos..."
rm -rf "$HOME_DIR"

detail "Criando diretórios da chain..."
mkdir -p "$NOS_DIR"

successln "Dados antigos removidos."

infoln "Gerando configuração do genesis QBFT..."

detail "Chain ID: $CHAIN_ID"
detail "Conta do relayer: $RELAYER_ADDRESS"

# Endereços no "alloc" do Besu não usam o prefixo Ox.
RELAYER_ADDRESS_NO_PREFIX="${RELAYER_ADDRESS#0x}"

cat >"$HOME_DIR/qbftConfigFile.json" <<EOF
{
  "genesis": {
    "config": {
      "chainId": $CHAIN_ID,
      "muirglacierblock": 0,
      "berlinBlock": 0,
      "londonBlock": 0,
      "arrowGlacierBlock": 0,
      "grayGlacierBlock": 0,
      "shanghaiTime": 0,
      "cancunTime": 0,
      "zeroBaseFee": true,
      "qbft": {
        "blockperiodseconds": $BLOCK_PERIOD_SECONDS,
        "epochlength": $EPOCH_LENGTH,
        "requesttimeoutseconds": $REQUEST_TIMEOUT_SECONDS
      }
    },
    "nonce": "0x0",
    "timestamp": "0x58ee40ba",
    "gasLimit": "0x1fffffffffffff",
    "difficulty": "0x1",
    "mixHash": "0x63746963616c2062797a616e74696e65206661756c7420746f6c6572616e6365",
    "coinbase": "0x0000000000000000000000000000000000000000",
    "alloc": {
      "$RELAYER_ADDRESS_NO_PREFIX": {
        "privateKey": "$RELAYER_PRIVATE_KEY",
        "comment": "chave de desenvolvimento fixa, só para uso local/descartável",
        "balance": "$INITIAL_BALANCE"
      }
    }
  },
  "blockchain": {
    "nodes": {
      "generate": true,
      "count": $NUM_VALIDADORES
    }
  }
}
EOF

successln "Configuração do genesis gerada."

infoln "Gerando genesis e chaves dos validadores ($NUM_VALIDADORES nós)..."

detail "Executando besu operator generate-blockchain-config..."
"$BINARY" operator generate-blockchain-config \
	--config-file="$HOME_DIR/qbftConfigFile.json" \
	--to="$NETWORK_FILES_DIR" \
	--private-key-file-name=key \
	&>/dev/null

infoln "Adicionando contratos Indy ao genesis QBFT..."

INDY_CONTRACT_COUNT="$(jq 'length' "$INDY_CONTRACTS_GENESIS")"
MERGED_GENESIS="$NETWORK_FILES_DIR/genesis.indy.json"

# O genesis oficial usa enderecos com prefixo 0x; normalizamos as chaves do
# alloc e preservamos qualquer conta ja declarada pelo modulo Besu.
jq --slurpfile indy "$INDY_CONTRACTS_GENESIS" '
  ($indy[0] | with_entries(.key |= sub("^0x"; ""))) as $indy_alloc
  | .alloc = ($indy_alloc + .alloc)
' "$NETWORK_FILES_DIR/genesis.json" >"$MERGED_GENESIS"

mv "$MERGED_GENESIS" "$NETWORK_FILES_DIR/genesis.json"

successln "$INDY_CONTRACT_COUNT entradas de contratos Indy adicionadas ao genesis."

infoln "Distribuindo chaves e montando static-nodes..."

# cada diretorio de keys/ eh um validador (nome = endereco); o i-esimo vai
# para o host i
mapfile -t CHAVES < <(find "$NETWORK_FILES_DIR/keys" -mindepth 1 -maxdepth 1 -type d | sort)
ENODES=()
for i in "${!VALIDADORES[@]}"; do
	mkdir -p "$NOS_DIR/$i"
	cp "${CHAVES[$i]}/key" "${CHAVES[$i]}/key.pub" "$NOS_DIR/$i/"
	PUB="$(cat "${CHAVES[$i]}/key.pub")"
	ENODES+=("enode://${PUB#0x}@${VALIDADORES[$i]}:30303")
	detail "no $i: ${VALIDADORES[$i]} ($(basename "${CHAVES[$i]}"))"
done

printf '%s\n' "${ENODES[@]}" | jq -R . | jq -s . >"$HOME_DIR/static-nodes.json"

successln "Chain $NETWORK_NAME configurada."
detail "Genesis: $NETWORK_FILES_DIR/genesis.json"
detail "Nos:     $NOS_DIR"
