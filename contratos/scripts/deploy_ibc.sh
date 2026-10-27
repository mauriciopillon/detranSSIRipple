#!/usr/bin/env bash
# Deploy dos contratos IBC (yui-ibc-solidity) numa chain besu (besu_chain ou
# indy_besu), via Foundry. Comum as duas redes: os enderecos vao para
# $DEPLOYMENTS_DIR/$NETWORK_NAME.json, na pasta da rede.
#
# O script Deploy.s.sol do próprio yui-ibc-solidity faz o deploy
# dos contratos num unico script
#
# Como usar:
#   NETWORK_NAME=besu_chain \
#   RPC_URL=http://127.0.0.1:8545 \
#   MNEMONIC_INDEX=0 \
#   DEPLOYMENTS_DIR=besu/deployments \
#   ./deploy_ibc.sh

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/utils.sh"

NETWORK_NAME="${NETWORK_NAME:?NETWORK_NAME precisa ser definido}"
RPC_URL="${RPC_URL:?RPC_URL precisa ser definido}"
MNEMONIC_INDEX="${MNEMONIC_INDEX:?MNEMONIC_INDEX precisa ser definido}"

# Mesmo mnemônico da conta do relayer; o indice 0 e a conta 0x6273... (a mesma
# nas duas redes). É essa conta que faz o deploy e depois vira dona dos contratos. 
# NAO MUDAR A FRASE
MNEMONIC="${MNEMONIC:-candy maple cake sugar pudding cream honey rich smooth crumble sweet treat}"

SOLIDITY_DIR="$SCRIPT_DIR/../../src_codes/yui-ibc-solidity"
DEPLOYMENTS_DIR="${DEPLOYMENTS_DIR:?DEPLOYMENTS_DIR precisa ser definido (pasta deployments da rede)}"
OUT_FILE="$DEPLOYMENTS_DIR/$NETWORK_NAME.json"

FORGE_BIN="${FORGE_BIN:-forge}"
CAST_BIN="${CAST_BIN:-cast}"

if ! command -v "$FORGE_BIN" >/dev/null 2>&1; then
	errorln "Binário forge não encontrado no PATH"
	exit 1
fi

infoln "Deployando contratos IBC em $NETWORK_NAME ($RPC_URL)..."

CHAIN_ID="$("$CAST_BIN" chain-id --rpc-url "$RPC_URL")"
detail "Chain ID: $CHAIN_ID"

(
	cd "$SOLIDITY_DIR"
	TEST_MNEMONIC="$MNEMONIC" \
	TEST_MNEMONIC_INDEX="$MNEMONIC_INDEX" \
	"$FORGE_BIN" script --legacy --use solc:0.8.24 --fork-url "$RPC_URL" --broadcast \
		./tests/foundry/src/Deploy.s.sol
)

successln "Contratos deployados (sem conhecimento de palavra para isso)."

infoln "Extraindo endereços do broadcast log..."

BROADCAST_FILE="$SOLIDITY_DIR/broadcast/Deploy.s.sol/$CHAIN_ID/run-latest.json"

mkdir -p "$DEPLOYMENTS_DIR"

python3 - "$BROADCAST_FILE" "$OUT_FILE" "$NETWORK_NAME" "$CHAIN_ID" <<'PYEOF'
import json
import sys

broadcast_file, out_file, network_name, chain_id = sys.argv[1:5]

with open(broadcast_file) as f:
    data = json.load(f)

addresses = {}
for tx in data["transactions"]:
    if tx.get("transactionType") == "CREATE":
        addresses[tx["contractName"]] = tx["contractAddress"]

out = {
    "network_name": network_name,
    "chain_id": int(chain_id),
    "ibc_handler": addresses.get("OwnableIBCHandler"),
    "mock_client": addresses.get("MockClient"),
    "qbft_client": addresses.get("QBFTClient"),
    "ics20_transfer": addresses.get("ICS20Transfer"),
    "mock_app": addresses.get("IBCMockApp"),
    "test_erc20": addresses.get("ERC20Token"),
}

with open(out_file, "w") as f:
    json.dump(out, f, indent=2)
    f.write("\n")

print(json.dumps(out, indent=2))
PYEOF

successln "Endereços salvos em $OUT_FILE"
