[⬅ Voltar ao README](../../README.md)

# Pagamento

Com o pedido em `AGUARDANDO_PAGAMENTO`, a carteira do comprador assina na XRPLEVM uma
transferência ao vendedor e a entrega numa VP com o id do pagamento. A conta de cada parte é
o endereço do seu `did:ethr`. O Detran envia a VP pelo `cc_transferencia`, que confere valor,
destino, chainId e id contra o pedido e a passa ao `cc_ibc`. A XRPLEVM executa a transação e
devolve o resultado no ack. O registro do pagamento executado já pede a nova CRLV, por isso
fica para a [execução do contrato](execucao-contrato.md).

![Pagamento](../svgs/pagamento.svg)

## Subir parte por parte

Com a [autenticação](autenticacao.md#subir-parte-por-parte) no ar:

```bash
make up-xrplevm             # xrplevm-a (gera a imagem do exrpd na primeira vez)
make channel-pagamento      # porta fabric-events no cc_ibc, channel e client do Fabric autorizado na XRPLEVM
make configurar-processo    # de novo: grava o canal, o timeout e o chainId do pagamento
make up-relayer-pagamento   # relayer do pagamento em container
```

Os clientes do `cadastro-inicial` (que exige a XRPLEVM no ar) já recebem saldo. Uma carteira
criada depois recebe com `make financiar-carteiras CARTEIRAS=<nome>`.

Conferir:

```bash
# mostra somente erros do peer CLI
export FABRIC_LOGGING_SPEC=ERROR

# XRPLEVM no ar e seu chainID
cast chain-id --rpc-url http://127.0.0.1:8545   # 1450001

# configuracao do pagamento no cc_transferencia
./fabric/identidades/invocar.sh svc-detran cc_transferencia '{"function":"ConsultarConfig","Args":[]}' query |
	jq '{portaPagamento, canalPagamento, timeoutPagamentoSeg, chainIdPagamento}'
```

## Fluxo pelo terminal

A partir do pedido em `AGUARDANDO_PAGAMENTO` do
[fluxo da autenticação](autenticacao.md#fluxo-pelo-terminal), no mesmo terminal (`PLACA`):

**1. Preparar o terminal**

```bash
# atalho do invocar 
INVOCAR=./fabric/identidades/invocar.sh

# rpc evm da XRPLEVM
XRPLEVM_RPC=http://127.0.0.1:8545

# id do pedido da placa criado na autenticacao 
PEDIDO="$($INVOCAR svc-detran cc_transferencia '{"function":"ListarPedidos","Args":[]}' query |
	jq -r --arg p "$PLACA" '[.[] | select(.placa == $p and .estado == "AGUARDANDO_PAGAMENTO")][0].id')"

# consulta do pedido no cc_transferencia
pedido() { $INVOCAR svc-detran cc_transferencia "{\"function\":\"ConsultarPedido\",\"Args\":[\"$PEDIDO\"]}" query; }
pedido | jq '{estado, valorVeiculo, contaXRPLOrigem, contaXRPLComprador, idPagamento}'
```

**2. Antes do pagamento: saldos**

```bash
# depositar saldo na carteira do comprador
make financiar-carteiras CARTEIRAS=comprador

# saldos das contas antes do pagamento
printf 'Saldo Comprador: %s\nSaldo Vendedor: %s\n' \
	"$(cast balance "$(pedido | jq -r .contaXRPLComprador)" --ether --rpc-url "$XRPLEVM_RPC")" \
	"$(cast balance "$(pedido | jq -r .contaXRPLOrigem)" --ether --rpc-url "$XRPLEVM_RPC")"
```

**3. Comprador assina a transação e monta a VP (passos 1 e 2 do diagrama)**

```bash
# a carteira do comprador assina a transferencia ao vendedor
PAGO="$(curl -s -X POST http://127.0.0.1:8080/pagar -H 'Content-Type: application/json' \
	-d "$(pedido | jq -c --arg c comprador '{carteira: $c, idPagamento, destino: .contaXRPLOrigem, valor: .valorVeiculo}')")"
    
# monta a vp com o id do pagamento 
VP="$(jq -c .vp <<<"$PAGO")"

# hash da tx assinada
HASH="$(jq -r .hash <<<"$PAGO")"
```

**4. Front envia o pagamento ao Fabric (passos 3 e 4)**

```bash
# o cc_transferencia confere a VP contra o pedido e a envia pelo cc_ibc
$INVOCAR svc-detran cc_transferencia "$(jq -cn --arg p "$PEDIDO" --arg vp "$VP" '{function: "EnviarPagamento", Args: [$p, $vp]}')"

# pacote IBC no cc_ibc: PENDENTE enquanto o relayer nao traz o ack
$INVOCAR svc-detran cc_ibc "$(pedido | jq -c '{function: "ConsultarPagamento", Args: [.idPagamento]}')" query | jq .estado
```

**5. Processamento na XRPLEVM (passos 5 a 10)**

```bash
# o relayer leva o pacote ao fabric-events e traz o ack (Ctrl+C sai)
make logs-relayer

# saldo do comprador vendedor 
printf 'Saldo Comprador: %s\nSaldo Vendedor: %s\n' \
	"$(cast balance "$(pedido | jq -r .contaXRPLComprador)" --ether --rpc-url "$XRPLEVM_RPC")" \
	"$(cast balance "$(pedido | jq -r .contaXRPLOrigem)" --ether --rpc-url "$XRPLEVM_RPC")"
```

**6. Ack no Fabric (passos 11 e 12)**

```bash
# ACK com resultado (status, hash, gas usado e motivo, se houver) ou TIMEOUT
$INVOCAR svc-detran cc_ibc "$(pedido | jq -c '{function: "ConsultarPagamento", Args: [.idPagamento]}')" query | jq --arg h "$HASH" '{estado, status: .resultado.status, hash: .resultado.hash, gasUsado: .resultado.gas_used, motivo: .resultado.reason, mesmo_hash: ((.resultado.hash // "" | ascii_downcase) == ($h | ascii_downcase))}'
```

O pedido continua em `AGUARDANDO_PAGAMENTO` até o registro.

## Resultados

| Resultado | O que o `RegistrarPagamento` faz | Próximo passo |
|---|---|---|
| `success` | Grava o hash e pede a nova CRLV (`AGUARDANDO_CRLV`) | Execução do contrato |
| `rejected` (ex.: sem saldo) | Nada muda; a XRPLEVM não consumiu nonce nem reservou o id | Reenviar a mesma VP (`ReenviarPagamento`) |
| `reverted` | Tentativa seguinte com id novo (`keccak256("<pedido>#n")`), sem VP | Pagar de novo (VP nova) |
| `TIMEOUT` / erro IBC | Nada muda | Reenviar a mesma VP; o backend faz isso sozinho |

O registro só é aceito com o ack no `cc_ibc` (`PAGAMENTO_PENDENTE` antes disso). Um segundo
envio com o anterior pendente ou já executado é recusado. O timeout do pacote é de 3600 s
(`TIMEOUT_PAGAMENTO_SEG` no `configurar-processo`).

## Testes

| Alvo | O que cobre | Precisa no ar |
|---|---|---|
| `make test-credenciais` | Conta do DID, id do pagamento e formato da VP | nada |
| `make teste-canal-pagamento` | VP direto pelo `cc_ibc` até a XRPLEVM | `make up` |
| `make teste-envio-pagamento` | VPs que não pagam o pedido recusadas antes do `cc_ibc`; a certa executada | `make up` |
| `make teste-registro-pagamento` | `rejected`, reenvio da mesma VP, `success` e conclusão | `make up` |
| `make fluxo-pagamento` | Pelo front: `rejected`, `reverted` (conta do vendedor delegada por EIP-7702 a um contrato que reverte) e timeout com reenvio pelo backend até `CONCLUIDO`; auditoria das três chains | `make up` |

## Derrubar

```bash
make down
```

---

[⬅ Voltar ao README](../../README.md)
