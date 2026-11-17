# Pagamento Fabric -> XRPLEVM

`create_vp.py -> cc_ibc.EnviarPagamento -> IBC -> XRPLEVM -> ack -> cc_ibc.ConsultarPagamento`

## Execucao do fluxo


### 1. Autorizar a porta no Fabric

Permita que o `cc_ibc` envie os pacotes de pagamento pela porta `fabric-events`:

```bash
./fabric/identidades/invocar.sh svc-detran cc_ibc \
  '{"function":"BindPortaMensagens","Args":["fabric-events","cc_ibc"]}'
```

Execute uma vez por estado da rede, ou quando precisar alterar a autorizacao.
A identidade precisa de `papel=detran` ou ser admin da DetranMSP.
A chamada substitui a lista de chaincodes autorizados nesta porta; preserve
outros remetentes caso existam. Nao altera a porta `transfer`.

### 2. Abrir o path especifico de fabric-events

Use o home em que as duas chains e as chaves ja estao configuradas:

```bash
RLY_BIN=relayer/build/yrly
RLY_HOME=relayer/home/xrpl_fabric_pagamento
RLY_PATH=xrplevm-a-fabric-pagamento
```

```bash
cat > "$RLY_HOME/path.json" <<'JSON'
{
  "src": {
    "chain-id": "xrplevm_1450001-1",
    "client-id": "", "connection-id": "", "channel-id": "",
    "port-id": "fabric-events", "order": "unordered", "version": "fabric-events-1"
  },
  "dst": {
    "chain-id": "fabric_detran",
    "client-id": "", "connection-id": "", "channel-id": "",
    "port-id": "fabric-events", "order": "unordered", "version": "fabric-events-1"
  },
  "strategy": {"type": "naive"}
}
JSON

"$RLY_BIN" --home "$RLY_HOME" paths add \
  xrplevm_1450001-1 fabric_detran "$RLY_PATH" --file="$RLY_HOME/path.json"
"$RLY_BIN" --home "$RLY_HOME" tx clients "$RLY_PATH"
"$RLY_BIN" --home "$RLY_HOME" tx connection "$RLY_PATH"
"$RLY_BIN" --home "$RLY_HOME" tx channel "$RLY_PATH"

"$RLY_BIN" --home "$RLY_HOME" paths list --json > "$RLY_HOME/paths.local.json"
CLIENT_FABRIC=$(jq -er --arg path "$RLY_PATH" \
  '.[$path].src["client-id"]' "$RLY_HOME/paths.local.json")
CANAL_IBC=$(jq -er --arg path "$RLY_PATH" \
  '.[$path].dst["channel-id"]' "$RLY_HOME/paths.local.json")
printf 'Client na XRPLEVM: %s\nCanal no Fabric: %s\n' "$CLIENT_FABRIC" "$CANAL_IBC"
```

Nao presumir `fabric-msp-0` ou `channel-0`. 

### 3. Autorizar o client Fabric na XRPLEVM

Submeta e vote na proposta de governanca. O voto e feito imediatamente porque
a janela de votacao da chain local e curta:

```bash
MSYS_NO_PATHCONV=1 docker compose \
  -f src_codes/xrplevm-module/docker/docker-compose.yaml exec -T \
  -e CLIENT_FABRIC="${CLIENT_FABRIC:?}" xrplevm-a bash -s <<'BASH'
set -euo pipefail
tx() {
  /app/bin/exrpd tx "$@" \
    --from alice --chain-id xrplevm_1450001-1 \
    --home /app/.exrpd --keyring-backend test \
    --node tcp://localhost:26657 \
    --gas 600000 --fees 20000000000000000axrp --output json -y
}
RESULT=$(tx fabric-events update-config \
  --allowed-client "$CLIENT_FABRIC" \
  --execution-gas-limit 1000000 --deposit 1axrp)
echo "$RESULT" | jq -e '.code == 0' >/dev/null
HASH=$(echo "$RESULT" | jq -er '.txhash')
for attempt in $(seq 1 30); do
  if RECEIPT=$(/app/bin/exrpd query tx "$HASH" \
    --node tcp://localhost:26657 --output json 2>/dev/null); then
    echo "$RECEIPT" | jq -e '.code == 0' >/dev/null
    ID=$(echo "$RECEIPT" | jq -er \
      '[.events[].attributes[] | select(.key == "proposal_id") | .value][0]')
    tx gov vote "$ID" yes
    for check in $(seq 1 30); do
      STATUS=$(/app/bin/exrpd query gov proposal "$ID" \
        --node tcp://localhost:26657 --output json | jq -er '.proposal.status')
      case "$STATUS" in
        PROPOSAL_STATUS_PASSED) echo "$STATUS"; exit 0 ;;
        PROPOSAL_STATUS_REJECTED|PROPOSAL_STATUS_FAILED) echo "$STATUS"; exit 1 ;;
      esac
      sleep 1
    done
    echo "Confira a proposta $ID antes de continuar." >&2
    exit 1
  fi
  sleep 1
done
exit 1
BASH

MSYS_NO_PATHCONV=1 docker compose \
  -f src_codes/xrplevm-module/docker/docker-compose.yaml exec -T xrplevm-a \
  /app/bin/exrpd query fabric-events config --node tcp://localhost:26657
```


### 4. Iniciar o relay desse path

Em outro terminal, em `detran/`:

```bash
relayer/build/yrly --home relayer/home/xrpl_fabric_pagamento \
  service start xrplevm-a-fabric-pagamento
```

Mantenha o processo ativo durante o envio e o retorno do ack.

### 5. Criar a VP e enviar ao Fabric

No terminal original, ajuste os parametros no inicio de `xrplevm/scripts/create_vp.py`
e crie a VP depois da autorizacao, pois a governanca pode consumir o nonce da Alice:

```bash
(cd xrplevm/scripts && python create_vp.py)
```

Confira os parametros do script: ID textual do pedido, sender, receiver, valor
e `NONCE = None` para este teste. Depois de assinar, nao envie outra
transacao do sender antes da execucao IBC.

Para o exemplo padrao com Bob como destinatario, registre seu saldo inicial:

```bash
BOB=$(jq -er '.accounts[] | select(.name == "bob") | .evm_address' \
  src_codes/xrplevm-module/config/user-accounts.json)
BOB_ANTES=$(cast balance "$BOB" --rpc-url http://127.0.0.1:8545)

PAYLOAD=$(jq -c --arg canal "${CANAL_IBC:?}" \
  --arg timeout "$((($(date +%s) + 3600) * 1000000000))" \
  '{function:"EnviarPagamento",Args:[$canal,(.|tojson),$timeout]}' \
  xrplevm/scripts/vp.transaction.json)

./fabric/identidades/invocar.sh svc-detran cc_ibc "$PAYLOAD"
```

O commit Fabric confirma o envio, nao o pagamento.
Se ocorrer `MVCC_READ_CONFLICT`, repita o envio da mesma VP, sem recria-la.
Se alterou o receiver no script, consulte esse endereco em vez de Bob.

### 6. Consultar o resultado e o saldo

Aguarde o retorno do ack e consulte no Fabric:

```bash
ID_PEDIDO=$(jq -er '.payment.id_pedido' xrplevm/scripts/vp.transaction.json)
PAYLOAD=$(jq -cn --arg id "$ID_PEDIDO" \
  '{function:"ConsultarPagamento",Args:[$id]}')

./fabric/identidades/invocar.sh svc-detran cc_ibc "$PAYLOAD" query \
  > xrplevm/scripts/payment.result.local.json
jq . xrplevm/scripts/payment.result.local.json
```

`estado` indica `PENDENTE`, `ACK` ou `TIMEOUT`. Em `ACK`, `erro_ibc` sinaliza falha
da aplicacao IBC. Caso contrario, `resultado.status` distingue:

- `success`: execucao EVM bem-sucedida.
- `reverted`: execucao revertida, com consumo de gas/nonce.
- `rejected`: recusada antes da execucao, sem consumir gas/nonce do sender.

Somente depois de confirmar `ACK` e `success`, consulte a XRPLEVM:

```bash
EVM_HASH=$(jq -er \
  'select(.estado == "ACK" and .resultado.status == "success") | .resultado.hash' \
  xrplevm/scripts/payment.result.local.json)

cast rpc fabric_getTransactionByHash "${EVM_HASH:?}" \
  --rpc-url http://127.0.0.1:8545
cast balance "$BOB" --ether --rpc-url http://127.0.0.1:8545
BOB_DEPOIS=$(cast balance "$BOB" --rpc-url http://127.0.0.1:8545)
python -c 'import sys; print("Acrescimo em axrp:", int(sys.argv[2])-int(sys.argv[1]))' \
  "$BOB_ANTES" "$BOB_DEPOIS"
```

Para 1 XRP, o acrescimo esperado e `1000000000000000000 axrp`. `--ether` apenas
formata as 18 casas decimais; o ativo continua sendo XRP. No registro XRPLEVM,
`input` e o texto original codificado em hexadecimal UTF-8 e `outer_tx_hash`
identifica a transacao IBC. A execucao interna e consultada por `fabric_*`, nao
como transacao Ethereum independente por `eth_getTransactionByHash`.

O registro Fabric `pagamento/<id_pedido>` guarda identidade, digest dos bytes
assinados, canal e sequencia da ultima tentativa. Um reenvio exige a mesma identidade, canal e
transacao, depois de erro IBC, timeout confirmado ou resultado `rejected`.
Execucoes pendentes, bem-sucedidas ou revertidas nao podem ser reenviadas.

Para outro pagamento, gere uma VP com outro ID e nonce atualizado.