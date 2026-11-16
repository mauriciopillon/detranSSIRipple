#!/usr/bin/env bash
# Deploy do DetranEmissor na chain ja com o IBCHandler, e bind da porta emissao.
# Como usar (depois de deploy_ibc.sh):
#   NETWORK_NAME=indy_besu \
#   RPC_URL=http://127.0.0.1:8645 \
#   MNEMONIC_INDEX=0 \
#   DEPLOYMENTS_DIR=indy-besu/deployments \
#   ./deploy_detran_emissor.sh

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/utils.sh"

NETWORK_NAME="${NETWORK_NAME:?NETWORK_NAME precisa ser definido}"
RPC_URL="${RPC_URL:?RPC_URL precisa ser definido}"
MNEMONIC_INDEX="${MNEMONIC_INDEX:?MNEMONIC_INDEX precisa ser definido}"
DEPLOYMENTS_DIR="${DEPLOYMENTS_DIR:?DEPLOYMENTS_DIR precisa ser definido (pasta deployments da rede)}"
PORTA="${PORTA:-emissao}"
# porta do cc_ibc do outro lado do channel
PORTA_FABRIC="${PORTA_FABRIC:-emissao}"

# conta do Detran (CHAVE_DETRAN em credenciais/src/detran.rs): o emissor que confirma
EMISSOR="${EMISSOR:-0xf17f52151ebef6c7334fad080c5704d77216b732}"

# mesma conta dona do IBCHandler (deploy_ibc.sh): bindPort e onlyOwner
MNEMONIC="${MNEMONIC:-candy maple cake sugar pudding cream honey rich smooth crumble sweet treat}"

APP_DIR="$SCRIPT_DIR/../detran-emissor"
OUT_FILE="$DEPLOYMENTS_DIR/$NETWORK_NAME.json"

FORGE_BIN="${FORGE_BIN:-forge}"
CAST_BIN="${CAST_BIN:-cast}"

if [[ ! -f "$OUT_FILE" ]]; then
	errorln "Nao achei $OUT_FILE - rode deploy_ibc.sh primeiro (precisa do ibc_handler)"
	exit 1
fi

IBC_HANDLER="$(python3 -c "import json; print(json.load(open('$OUT_FILE'))['ibc_handler'])")"
CHAIN_ID="$("$CAST_BIN" chain-id --rpc-url "$RPC_URL")"

infoln "Deployando DetranEmissor (emissor $EMISSOR, porta do Fabric $PORTA_FABRIC) e ligando a porta $PORTA..."
(
	cd "$APP_DIR"
	"$FORGE_BIN" script script/DeployDetranEmissor.s.sol:DeployDetranEmissor \
		--rpc-url "$RPC_URL" \
		--mnemonics "$MNEMONIC" \
		--mnemonic-indexes "$MNEMONIC_INDEX" \
		--broadcast \
		--sig "run(address,string,string,address)" \
		"$IBC_HANDLER" "$PORTA" "$PORTA_FABRIC" "$EMISSOR"
)

successln "DetranEmissor deployado na porta $PORTA."

BROADCAST_FILE="$APP_DIR/broadcast/DeployDetranEmissor.s.sol/$CHAIN_ID/run-latest.json"

python3 - "$BROADCAST_FILE" "$OUT_FILE" "$PORTA" <<'PYEOF'
import json
import sys

broadcast_file, out_file, porta = sys.argv[1:4]

with open(broadcast_file) as f:
    data = json.load(f)

addr = next(tx["contractAddress"] for tx in data["transactions"]
            if tx.get("transactionType") == "CREATE" and tx["contractName"] == "DetranEmissor")

with open(out_file) as f:
    out = json.load(f)

out["detran_emissor"] = addr
out["detran_emissor_porta"] = porta

with open(out_file, "w") as f:
    json.dump(out, f, indent=2)
    f.write("\n")

print(json.dumps(out, indent=2))
PYEOF

successln "Endereco salvo em $OUT_FILE"
