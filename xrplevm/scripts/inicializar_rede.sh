#!/usr/bin/env bash
# Inicializacao compartilhada: quatro validadores e um observador, cinco homes.
set -euo pipefail
umask 077
source /detran/scripts/rede_comum.sh
: "${CHAIN_ID:?CHAIN_ID ausente}"
BIN=/app/bin/exrpd
NOS=(validador-0 validador-1 validador-2 validador-3 observador)
BASE=/rede/validador-0
GENESIS="$BASE/config/genesis.json"

# Nunca mistura estado de uma inicializacao parcial com uma rede nova.
existentes=0
for no in "${NOS[@]}"; do
  [[ ! -e "/rede/$no/config/genesis.json" ]] || existentes=$((existentes + 1))
done
if [[ "$existentes" != 0 ]]; then
  [[ "$existentes" == 5 ]] || { echo "Inicializacao XRPLEVM parcial: preserve os volumes e confira o estado." >&2; exit 1; }
  referencia=$(sha256sum "$GENESIS" | cut -d' ' -f1)
  for no in "${NOS[@]}"; do
    jq -e --arg chain "$CHAIN_ID" --arg papel "$no" \
      '.version == 1 and .chain_id == $chain and .papel == $papel and .validadores == 4' \
      "/rede/$no/topologia.json" >/dev/null
    [[ "$(jq -r .chain_id "/rede/$no/config/genesis.json")" == "$CHAIN_ID" ]]
    [[ "$(sha256sum "/rede/$no/config/genesis.json" | cut -d' ' -f1)" == "$referencia" ]]
  done
  echo "XRPLEVM ja inicializada: preservando os cinco nos."
  exit 0
fi

for no in "${NOS[@]}"; do
  "$BIN" init "xrplevm-a-$no" --home "/rede/$no" --chain-id "$CHAIN_ID" >/dev/null
  "$BIN" --home "/rede/$no" config set client chain-id "$CHAIN_ID" --chain-id "$CHAIN_ID"
  "$BIN" --home "/rede/$no" config set client keyring-backend test
done

# A carteira Alice permanece no observador para funding e proposta de governanca.
# As chaves de consenso dos validadores nunca sao montadas no observador.
MNEMONICO=$(jq -er '.accounts[] | select(.name == "alice") | .mnemonic' /detran/user-accounts.json)
for destino in "$BASE:validator" /rede/observador:alice; do
  home="${destino%:*}"; chave="${destino##*:}"
  if ! printf '%s\n' "$MNEMONICO" | "$BIN" keys add "$chave" --recover \
    --home "$home" --keyring-backend test --algo eth_secp256k1 >/dev/null 2>&1; then
    echo "Falha ao preparar carteira de desenvolvimento da XRPLEVM." >&2; exit 1
  fi
done
unset MNEMONICO
for i in 1 2 3; do
  "$BIN" keys add validator --home "/rede/validador-$i" \
    --keyring-backend test --algo eth_secp256k1 >/dev/null 2>&1
done

# Mesmos parametros monetarios/IBC da rede local anterior, com quatro gentxs.
TMP="$BASE/config/genesis.tmp.json"
jq '
  .consensus.params.block.max_gas = "10500000" |
  .app_state.crisis.constant_fee.denom = "axrp" |
  .app_state.evm.params.evm_denom = "axrp" |
  .app_state.gov.params.min_deposit = [{denom:"axrp", amount:"1"}] |
  .app_state.gov.params.voting_period = "10s" |
  .app_state.gov.params.expedited_voting_period = "5s" |
  .app_state.staking.params.bond_denom = "apoa" |
  .app_state.staking.params.unbonding_time = "86400s" |
  .app_state.feemarket.params.base_fee = "0" |
  .app_state.feemarket.params.no_base_fee = true |
  .app_state.bank.denom_metadata = [{description:"XRP is the gas token", denom_units:[{denom:"axrp",exponent:0},{denom:"xrp",exponent:18}], base:"axrp",display:"xrp",name:"XRP",symbol:"XRP"}] |
  .app_state.erc20.native_precompiles = ["0xeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee"] |
  .app_state.erc20.token_pairs = [{contract_owner:1,erc20_address:"0xeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee",denom:"axrp",enabled:true,owner_address:"ethm1zrxl239wa6ad5xge3gs68rt98227xgnjq0xyw2"}] |
  .app_state.slashing.params.slash_fraction_double_sign = "0" |
  .app_state.slashing.params.slash_fraction_downtime = "0"
' "$GENESIS" > "$TMP"
mv "$TMP" "$GENESIS"
for i in 0 1 2 3; do
  endereco=$("$BIN" keys show validator -a --home "/rede/validador-$i" --keyring-backend test)
  "$BIN" genesis add-genesis-account "$endereco" 1000000apoa,1000000000000000000000000000axrp --home "$BASE" >/dev/null
done
BOB=$(jq -er '.accounts[] | select(.name == "bob") | .cosmos_address' /detran/user-accounts.json)
for endereco in "$BOB" ethm1zrxl239wa6ad5xge3gs68rt98227xgnjq0xyw2; do
  if ! jq -e --arg addr "$endereco" '.app_state.bank.balances[] | select(.address == $addr)' "$GENESIS" >/dev/null; then
    "$BIN" genesis add-genesis-account "$endereco" 1000000000000000000000000000axrp --home "$BASE" >/dev/null
  fi
done

for i in 1 2 3; do cp "$GENESIS" "/rede/validador-$i/config/genesis.json"; done
for i in 0 1 2 3; do
  home="/rede/validador-$i"
  "$BIN" genesis gentx validator 1000000apoa --home "$home" --chain-id "$CHAIN_ID" \
    --keyring-backend test --gas-prices 0axrp >/dev/null
  if [[ "$i" != 0 ]]; then cp "$home"/config/gentx/*.json "$BASE/config/gentx/"; fi
done
"$BIN" genesis collect-gentxs --home "$BASE" >/dev/null
"$BIN" genesis validate --home "$BASE" >/dev/null
for no in "${NOS[@]}"; do
  if [[ "$no" != validador-0 ]]; then cp "$GENESIS" "/rede/$no/config/genesis.json"; fi
done

for no in "${NOS[@]}"; do
  peers=""
  for outro in "${NOS[@]}"; do
    [[ "$outro" != "$no" ]] || continue
    host="xrplevm-a-$outro"; [[ "$outro" != observador ]] || host=xrplevm-a
    id=$("$BIN" comet show-node-id --home "/rede/$outro")
    peers+="${peers:+,}$id@$host:26656"
  done
  home="/rede/$no"
  ajustar_toml "$home/config/config.toml" p2p persistent_peers "\"$peers\""
  ajustar_toml "$home/config/config.toml" p2p addr_book_strict false
  ajustar_toml "$home/config/config.toml" p2p allow_duplicate_ip true
  ajustar_toml "$home/config/config.toml" rpc laddr '"tcp://0.0.0.0:26657"'
  # metricas do CometBFT para o Prometheus da observabilidade
  ajustar_toml "$home/config/config.toml" instrumentation prometheus true
  ajustar_toml "$home/config/config.toml" instrumentation prometheus_listen_addr '":26660"'
  ativo=false; [[ "$no" != observador ]] || ativo=true
  ajustar_toml "$home/config/app.toml" json-rpc enable "$ativo"
  ajustar_toml "$home/config/app.toml" api enable "$ativo"
  ajustar_toml "$home/config/app.toml" grpc enable "$ativo"
  if [[ "$no" == observador ]]; then
    ajustar_toml "$home/config/app.toml" json-rpc address '"0.0.0.0:8545"'
    ajustar_toml "$home/config/app.toml" json-rpc ws-address '"0.0.0.0:8546"'
    ajustar_toml "$home/config/app.toml" api address '"tcp://0.0.0.0:1317"'
    ajustar_toml "$home/config/app.toml" grpc address '"0.0.0.0:9090"'
  fi
  jq -n --arg chain "$CHAIN_ID" --arg papel "$no" \
    '{version:1,chain_id:$chain,papel:$papel,validadores:4}' > "$home/topologia.json"
done
echo "XRPLEVM inicializada: quatro validadores e um observador RPC."
