#!/usr/bin/env bash
# deploy do FabricMSPClient.sol (light client "fabric-msp", Besu
# valida Fabric) + FabricEndorsementVerifier na chain besu (besu_chain ou
# indy_besu) já com o IBCHandler deployado, e registro do client type "fabric-msp".
#
# Como usar (depois de deploy_ibc.sh já ter rodado):
#   NETWORK_NAME=besu_chain \
#   RPC_URL=http://127.0.0.1:8545 \
#   MNEMONIC_INDEX=0 \
#   DEPLOYMENTS_DIR=besu/deployments \
#   ./deploy_fabric_msp_client.sh

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/utils.sh"

NETWORK_NAME="${NETWORK_NAME:?NETWORK_NAME precisa ser definido}"
RPC_URL="${RPC_URL:?RPC_URL precisa ser definido}"
MNEMONIC_INDEX="${MNEMONIC_INDEX:?MNEMONIC_INDEX precisa ser definido}"

# Mesma conta dona do IBCHandler (deploy_ibc.sh) - registerClient é onlyOwner.
MNEMONIC="${MNEMONIC:-candy maple cake sugar pudding cream honey rich smooth crumble sweet treat}"

LIGHTCLIENT_DIR="$SCRIPT_DIR/../fabric-msp-client"
DEPLOYMENTS_DIR="${DEPLOYMENTS_DIR:?DEPLOYMENTS_DIR precisa ser definido (pasta deployments da rede)}"
OUT_FILE="$DEPLOYMENTS_DIR/$NETWORK_NAME.json"

FORGE_BIN="${FORGE_BIN:-forge}"
CAST_BIN="${CAST_BIN:-cast}"

if [[ ! -f "$OUT_FILE" ]]; then
	errorln "Não achei $OUT_FILE - rode deploy_ibc.sh primeiro (precisa do ibc_handler)"
	exit 1
fi

IBC_HANDLER="$(python3 -c "import json; print(json.load(open('$OUT_FILE'))['ibc_handler'])")"
if [[ -z "$IBC_HANDLER" || "$IBC_HANDLER" == "None" ]]; then
	errorln "ibc_handler não encontrado em $OUT_FILE"
	exit 1
fi

CHAIN_ID="$("$CAST_BIN" chain-id --rpc-url "$RPC_URL")"

infoln "Deployando FabricEndorsementVerifier + FabricMSPClient e registrando client type fabric-msp..."
(
	cd "$LIGHTCLIENT_DIR"
	"$FORGE_BIN" script script/DeployAndRegister.s.sol:DeployAndRegister \
		--rpc-url "$RPC_URL" \
		--mnemonics "$MNEMONIC" \
		--mnemonic-indexes "$MNEMONIC_INDEX" \
		--broadcast \
		--sig "run(address)" "$IBC_HANDLER"
)

successln "FabricMSPClient deployado e registrado."

infoln "Extraindo endereços e atualizando $OUT_FILE..."

BROADCAST_FILE="$LIGHTCLIENT_DIR/broadcast/DeployAndRegister.s.sol/$CHAIN_ID/run-latest.json"

python3 - "$BROADCAST_FILE" "$OUT_FILE" <<'PYEOF'
import json
import sys

broadcast_file, out_file = sys.argv[1:3]

with open(broadcast_file) as f:
    data = json.load(f)

addresses = {}
for tx in data["transactions"]:
    if tx.get("transactionType") == "CREATE":
        addresses[tx["contractName"]] = tx["contractAddress"]

with open(out_file) as f:
    out = json.load(f)

out["fabric_endorsement_verifier"] = addresses.get("FabricEndorsementVerifier")
out["fabric_msp_client"] = addresses.get("FabricMSPClient")

with open(out_file, "w") as f:
    json.dump(out, f, indent=2)
    f.write("\n")

print(json.dumps(out, indent=2))
PYEOF

successln "Endereços salvos em $OUT_FILE"
