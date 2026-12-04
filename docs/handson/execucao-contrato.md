[⬅ Voltar ao README](../../README.md)

# Execução do contrato

Com o pedido pago, o `cc_transferencia` pede ao Detran a nova CRLV por IBC. O `DetranEmissor`
(Indy-Besu) guarda o pedido e adia o ack; o oráculo emissor revoga a CRLV anterior, emite a
nova na carteira do comprador e confirma; o relayer leva o ack ao Fabric e o backend do front
conclui a transferência no `cc_veiculo`. O pagamento já foi feito, então a nova CRLV tem de
sair: nada é recusado por regra de negócio e cada passo é repetido até dar certo.

![Execução do contrato](../svgs/execucao_contrato.svg)

## Subir parte por parte

Com o [pagamento](pagamento.md#subir-parte-por-parte) no ar:

```bash
make indy-deploy-ibc          # IBCHandler e contratos IBC na Indy-Besu
make indy-deploy-multicall3   # Multicall3 (endereco fixo): o relayer manda o lote numa tx
make indy-deploy-fabric-msp   # client fabric-msp na Indy-Besu (verifica o endosso do Fabric)
make handshake-fabric-indy    # clients e connection Fabric <-> Indy-Besu (relayer/home)
make indy-deploy-emissor      # DetranEmissor ligado a porta emissao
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

**4. Oráculo revoga a CRLV anterior e emite a nova (passos 5 a 9)**

```bash
# evento EmissaoSolicitada, revogacao, emissao e eventuais AVISO ao Detran 
make logs-oraculo

# CRLVs no servico: a anterior revogada, a nova na carteira do comprador
curl -s http://127.0.0.1:8080/emitidas | jq '.[] | select(.tipo == "CRLV") | {id, carteira, revogada}'
```

**5. Confirmação e ack no Fabric (passos 10 a 12)**

```bash
# confirmarEmissao: situacao 2 = CONFIRMADA
cast call "$EMISSOR" "situacao(string)(uint8)" "$PEDIDO" --rpc-url "$INDY_RPC"

# ack no cc_ibc: PENDENTE, ACK ({ok, id da nova CRLV}) ou TIMEOUT
$INVOCAR svc-detran cc_ibc "{\"function\":\"QueryAck\",\"Args\":[\"emissao\",\"$CANAL\",\"$SEQ\"]}" query |
	jq '.estado, (.ack // "" | @base64d)'
```

**6. Conclusão da transferência (passos 13 a 15)**

```bash
# com o front no ar o backend conclui sozinho ao receber o AckRecebido; sem ele:
$INVOCAR svc-detran cc_transferencia "{\"function\":\"ConcluirTransferencia\",\"Args\":[\"$PEDIDO\"]}"

# pedido CONCLUIDO com a nova CRLV
pedido | jq '{estado, crlvAnterior, crlvNova}'

# veiculo com o novo dono e a nova CRLV
$INVOCAR svc-detran cc_veiculo "{\"function\":\"GetVeiculo\",\"Args\":[\"$PLACA\"]}" query | jq '{didProprietario, vcCRLVID, situacao}'
```

Os comprovantes (passos 16 e 17) só aparecem no front.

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
| `cd contratos/detran-emissor && forge test` | `DetranEmissor`: ack adiado, confirmação, sem recusa por regra de negócio, pacote com defeito, canal | nada |
| `make teste-canal-emissao` | Pacotes direto pelo `cc_ibc`: ack adiado, CredDef desconhecida aceita, pedido repetido recusado | até `channel-emissao` (para o relayer em container durante o teste) |
| `make teste-oraculo` | Oráculo: emissão, oráculo fora do ar, comprador sem carteira sem segurar outro pedido | até `channel-emissao`, `up-servico`, `up-oraculo` (para o relayer em container) |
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
