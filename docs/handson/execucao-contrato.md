[⬅ Voltar ao README](../../README.md)

# Execução do contrato

Com o pedido pago, o `cc_transferencia` pede ao Detran a nova CRLV por IBC. O `DetranEmissor`
(Indy-Besu) guarda o pedido e adia o ack. O oráculo emissor reserva a nova CRLV, assina a
revogação da anterior e confirma numa transação só: o `DetranEmissor` publica a revogação e
grava o ack juntos. A nova CRLV só vai para a carteira do comprador depois disso, então nunca há
duas CRLVs válidas da placa. O relayer leva o ack ao Fabric e o backend do front conclui a
transferência no `cc_veiculo`. O pagamento já foi feito, então a nova CRLV tem de
sair: nada é recusado por regra de negócio e cada passo é repetido até dar certo.

![Execução do contrato](../svgs/execucao_contrato.svg)

## Subir parte por parte

Com o [pagamento](pagamento.md#subir-parte-por-parte) no ar:

```bash
make indy-deploy-ibc          # IBCHandler e contratos IBC na Indy-Besu
make indy-deploy-multicall3   # Multicall3 (endereco fixo): o relayer manda o lote numa tx
make indy-deploy-fabric-msp   # client fabric-msp na Indy-Besu (verifica o endosso do Fabric)
make handshake-fabric-indy    # clients e connection Fabric <-> Indy-Besu (relayer/home)
make indy-deploy-emissor      # DetranEmissor ligado a porta emissao, com papel ENDORSER (publica a revogacao)
make channel-emissao          # porta emissao no cc_ibc e channel ate o DetranEmissor
make configurar-processo      # de novo: grava o channel da emissao no cc_transferencia
make up-oraculo               # oraculo emissor (log em credenciais/dados/oraculo.log)
make up-relayer               # relayer em container (gera a imagem na primeira vez)
make up-front                 # front e backend que conclui sozinho
```

Conferir:

```bash
# mostra somente erros do peer CLI
export FABRIC_LOGGING_SPEC=ERROR

# porta, channel e prazo da emissao gravadas no cc_transferencia 
./fabric/identidades/invocar.sh svc-detran cc_transferencia '{"function":"ConsultarConfig","Args":[]}' query | jq '{portaEmissao, canalEmissao, timeoutPacoteSeg}'

# endereco do contrato DetranEmissor na Indy-BEsu
jq -r .detran_emissor indy-besu/deployments/indy_besu.json

make logs-oraculo 
make logs-relayer

# papel do DetranEmissor no RoleControl da Indy-Besu (2 = ENDORSER)
cast call 0x0000000000000000000000000000000000006666 "getRole(address)(uint8)" "$(jq -r .detran_emissor indy-besu/deployments/indy_besu.json)" --rpc-url http://127.0.0.1:8645

curl -s http://127.0.0.1:50000/api/transferencias/escuta | jq
```

## Fluxo pelo terminal

A partir do pedido pago na XRPLEVM no [fluxo do pagamento](pagamento.md#fluxo-pelo-terminal),
ainda em `AGUARDANDO_PAGAMENTO`, no mesmo terminal (`PLACA`):

**1. Preparar o terminal**

```bash
# atalho do invocar
INVOCAR=./fabric/identidades/invocar.sh

# rpc do Indy
INDY_RPC=http://127.0.0.1:8645

# endereco do DetranEmissor na Indy-Besu
EMISSOR="$(jq -r .detran_emissor indy-besu/deployments/indy_besu.json)"

# channel da emissao no cc_ibc 
CANAL="$($INVOCAR svc-detran cc_transferencia '{"function":"ConsultarConfig","Args":[]}' query | jq -r .canalEmissao)"

# pedido mais recente da placa 
PEDIDO="$($INVOCAR svc-detran cc_transferencia '{"function":"ListarPedidos","Args":[]}' query |
	jq -r --arg p "$PLACA" '[.[] | select(.placa == $p)] | max_by(.criadoEm) | .id')"

# consulta do pedido
pedido() { $INVOCAR svc-detran cc_transferencia "{\"function\":\"ConsultarPedido\",\"Args\":[\"$PEDIDO\"]}" query; }
pedido | jq '{estado, hashPagamento, crlvAnterior}'
```

**2. Registro do pagamento (passos 1 a 3 do diagrama)**

```bash
# grava o hash e envia o SolicitaEmissaoCRLV pelo cc_ibc na mesma transacao (AGUARDANDO_CRLV)
$INVOCAR svc-detran cc_transferencia "{\"function\":\"RegistrarPagamento\",\"Args\":[\"$PEDIDO\"]}"

# sequencia do pacote da emissao
SEQ="$(pedido | jq -r .seqEmissao)"
pedido | jq '{estado, hashPagamento, seqEmissao}'
```

**3. Pedido no DetranEmissor (passo 4)**

```bash
# 0 = nao chegou, 1 = PENDENTE, 2 = CONFIRMADA
cast call "$EMISSOR" "situacao(string)(uint8)" "$PEDIDO" --rpc-url "$INDY_RPC"
```

**4. Oráculo revoga a anterior e confirma numa transação (passos 5 a 10)**

```bash
# evento EmissaoSolicitada, "ack gravado em X ms, entregue em Y ms" e eventuais AVISO ao Detran
make logs-oraculo

# confirmarEmissao: situacao 2 = CONFIRMADA
cast call "$EMISSOR" "situacao(string)(uint8)" "$PEDIDO" --rpc-url "$INDY_RPC"

# a transacao do ack (tx no log do oraculo) tem os eventos do RevocationRegistry (0x...2222)
#     e do DetranEmissor: revogacao e ack juntos
TX="$(docker logs detran_oraculo 2>&1 | grep "$PEDIDO (seq" | grep -o "tx 0x[0-9a-f]*" | tail -1 | cut -c4-)"
cast receipt "$TX" --json --rpc-url "$INDY_RPC" | jq '[.logs[].address] | unique'
```

Variáveis do oráculo: `ORACULO_INTERVALO_MS` (leitura dos eventos e do recibo, padrão 250),
`ORACULO_ESPERA_SEG` (1ª nova tentativa de um pedido que falhou, padrão 3) e
`ORACULO_ESPERA_MAX_SEG` (espera máxima entre tentativas, padrão 60).

**5. Entrega e ack no Fabric (passos 11 a 13)**

```bash
# CRLVs no servico: a anterior revogada, a nova na carteira do comprador (reservada so
#     entre a reserva e a confirmacao da transacao)
curl -s http://127.0.0.1:8080/emitidas | jq '.[] | select(.tipo == "CRLV") | {id, carteira, revogada, reservada}'

# ack no cc_ibc: PENDENTE, ACK ({ok, id da nova CRLV}) ou TIMEOUT
$INVOCAR svc-detran cc_ibc "{\"function\":\"QueryAck\",\"Args\":[\"emissao\",\"$CANAL\",\"$SEQ\"]}" query |
	jq '.estado, (.ack // "" | @base64d)'
```

**6. Conclusão da transferência (passos 14 a 16)**

```bash
# com o front no ar o backend conclui sozinho ao receber o AckRecebido; sem ele:
$INVOCAR svc-detran cc_transferencia "{\"function\":\"ConcluirTransferencia\",\"Args\":[\"$PEDIDO\"]}"

# pedido CONCLUIDO com a nova CRLV
pedido | jq '{estado, crlvAnterior, crlvNova}'

# veiculo com o novo dono e a nova CRLV
$INVOCAR svc-detran cc_veiculo "{\"function\":\"GetVeiculo\",\"Args\":[\"$PLACA\"]}" query | jq '{didProprietario, vcCRLVID, situacao}'
```

Os comprovantes (passos 17 e 18) só aparecem no front.

Pelo front: **Listar pedidos → Pagar** (e **Reenviar pagamento**, depois de um pagamento não
feito) faz o pagamento e o registro de uma vez.

**7. Pacote expirado (só com o `QueryAck` em `TIMEOUT`, fora do diagrama)**

```bash
# o mesmo pedido de emissao vai de novo com outra sequencia; o backend do front faz
#     isso sozinho pelo evento PacoteTimeout
$INVOCAR svc-detran cc_transferencia "{\"function\":\"ReenviarEmissao\",\"Args\":[\"$PEDIDO\"]}"
```

## Testes

| Alvo | O que cobre | Precisa no ar |
|---|---|---|
| `cd contratos/detran-emissor && forge test` | `DetranEmissor`: ack adiado, confirmação com a revogação na mesma transação (revogação recusada não grava ack), sem recusa por regra de negócio, pacote com defeito, canal | nada |
| `INDY_FORK=http://127.0.0.1:8645 forge test --match-contract DetranEmissorForkTest` | `DetranEmissor` contra o `RoleControl` e o `RevocationRegistry` reais, num fork local (nada é enviado) | `up-indy` e os artefatos do Detran |
| `cd credenciais && cargo test --test revogacao_assinada -- --ignored` | Revogação assinada pelo oráculo aceita pelo `RevocationRegistry` real (`eth_call`) e adulterada recusada | `up-indy` e os artefatos do Detran |
| `make teste-canal-emissao` | Pacotes direto pelo `cc_ibc`: ack adiado, CredDef desconhecida aceita, pedido repetido recusado (confirma com `confirmarEmissaoSemRevogar`) | até `channel-emissao` (para o relayer em container durante o teste) |
| `make teste-oraculo` | Oráculo: revogação e ack na mesma transação, emissão, oráculo fora do ar, comprador sem carteira sem segurar outro pedido | até `channel-emissao`, `up-servico`, `up-oraculo` (para o relayer em container) |
| `make fluxo-execucao` | AuthN/Z, pagamento, emissão e conclusão de ponta a ponta, revenda pelo novo dono e auditoria de privacidade | até `up-relayer` e `up-relayer-pagamento` (com ou sem o front) |
| `make teste-reenvio-emissao` | Pacote expirado reenviado e transferência concluída, com uma emissão só | `make up` (com ou sem o front) |
| `make fluxo-front` | O mesmo fluxo pela API do front, concluído pelo backend | `make up` |
| `make fluxo-garantias` | Oráculo fora do ar, front fora do ar e pacote expirado, todos concluindo, e auditoria | `make up` |

## Derrubar

```bash
make down
```

---

[⬅ Voltar ao README](../../README.md)
