#!/usr/bin/env bash
set -euo pipefail
HOMEDIR="${HOMEDIR:-/app/.exrpd}"
: "${CHAIN_ID:?CHAIN_ID ausente}"
: "${PAPEL:?PAPEL ausente}"
jq -e --arg chain "$CHAIN_ID" --arg papel "$PAPEL" \
  '.version == 1 and .chain_id == $chain and .papel == $papel and .validadores == 4' \
  "$HOMEDIR/topologia.json" >/dev/null
[[ "$(jq -r .chain_id "$HOMEDIR/config/genesis.json")" == "$CHAIN_ID" ]]
# intervalo entre blocos (CometBFT usa 5s); config local do no, vale a cada partida
source /detran/scripts/rede_comum.sh
ajustar_toml "$HOMEDIR/config/config.toml" consensus timeout_commit "\"${TIMEOUT_COMMIT:-1s}\""
exec /app/bin/exrpd start --home "$HOMEDIR" --chain-id "$CHAIN_ID" \
  --log_level info --json-rpc.api eth,txpool,personal,net,debug,web3,fabric
