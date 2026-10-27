#!/usr/bin/env bash
# Deploy do ConsultaPartesTeste (app IBC que responde o ConsultaPartes no lugar
# dos registros Indy, ate a T23) na chain ja com o IBCHandler, e bind da porta
# (padrao "detran").
#
# Como usar (depois de deploy_ibc.sh):
#   NETWORK_NAME=indy_besu \
#   RPC_URL=http://127.0.0.1:8645 \
#   MNEMONIC_INDEX=0 \
#   DEPLOYMENTS_DIR=indy-besu/deployments \
#   ./deploy_consulta_partes.sh

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/utils.sh"

NETWORK_NAME="${NETWORK_NAME:?NETWORK_NAME precisa ser definido}"
RPC_URL="${RPC_URL:?RPC_URL precisa ser definido}"
MNEMONIC_INDEX="${MNEMONIC_INDEX:?MNEMONIC_INDEX precisa ser definido}"
DEPLOYMENTS_DIR="${DEPLOYMENTS_DIR:?DEPLOYMENTS_DIR precisa ser definido (pasta deployments da rede)}"
PORTA="${PORTA:-detran}"

# mesma conta dona do IBCHandler (deploy_ibc.sh): bindPort e onlyOwner
MNEMONIC="${MNEMONIC:-candy maple cake sugar pudding cream honey rich smooth crumble sweet treat}"

APP_DIR="$SCRIPT_DIR/../consulta-partes"
OUT_FILE="$DEPLOYMENTS_DIR/$NETWORK_NAME.json"

FORGE_BIN="${FORGE_BIN:-forge}"
CAST_BIN="${CAST_BIN:-cast}"

if [[ ! -f "$OUT_FILE" ]]; then
	errorln "Nao achei $OUT_FILE - rode deploy_ibc.sh primeiro (precisa do ibc_handler)"
	exit 1
fi

IBC_HANDLER="$(python3 -c "import json; print(json.load(open('$OUT_FILE'))['ibc_handler'])")"
CHAIN_ID="$("$CAST_BIN" chain-id --rpc-url "$RPC_URL")"

infoln "Deployando ConsultaPartesTeste e ligando a porta $PORTA..."
(
	cd "$APP_DIR"
	"$FORGE_BIN" script script/DeployConsultaPartes.s.sol:DeployConsultaPartes \
		--rpc-url "$RPC_URL" \
		--mnemonics "$MNEMONIC" \
		--mnemonic-indexes "$MNEMONIC_INDEX" \
		--broadcast \
		--sig "run(address,string)" "$IBC_HANDLER" "$PORTA"
)

successln "ConsultaPartesTeste deployado na porta $PORTA."

BROADCAST_FILE="$APP_DIR/broadcast/DeployConsultaPartes.s.sol/$CHAIN_ID/run-latest.json"

python3 - "$BROADCAST_FILE" "$OUT_FILE" "$PORTA" <<'PYEOF'
import json
import sys

broadcast_file, out_file, porta = sys.argv[1:4]

with open(broadcast_file) as f:
    data = json.load(f)

addr = next(tx["contractAddress"] for tx in data["transactions"]
            if tx.get("transactionType") == "CREATE" and tx["contractName"] == "ConsultaPartesTeste")

with open(out_file) as f:
    out = json.load(f)

out["consulta_partes"] = addr
out["consulta_partes_porta"] = porta

with open(out_file, "w") as f:
    json.dump(out, f, indent=2)
    f.write("\n")

print(json.dumps(out, indent=2))
PYEOF

successln "Endereco salvo em $OUT_FILE"
