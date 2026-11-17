# Hands-on: Execução do contrato

Com o pedido pago, o `cc_transferencia` pede ao Detran a nova CRLV por IBC. O `DetranEmissor`
(Indy-Besu) guarda o pedido e adia o ack; o oráculo emissor revoga a CRLV anterior, emite a
nova na carteira do comprador e confirma; o relayer leva o ack ao Fabric e o backend do front
conclui a transferência no `cc_veiculo`. O pagamento já foi feito, então a nova CRLV tem de
sair: nada é recusado por regra de negócio e cada passo é repetido até dar certo.

![Execução do contrato](../../svgs/execucao_contrato.svg)

## Peças

Além das da [autenticação](../autenticacao/README.md):

| Peça | Onde | Papel |
|---|---|---|
| Contratos IBC na Indy-Besu | `src_codes/yui-ibc-solidity`, `contratos/fabric-msp-client` | `IBCHandler` e o client que verifica o endosso do Fabric |
| `DetranEmissor` | `contratos/detran-emissor` | App IBC da porta `emissao`: guarda o pedido e grava o ack com a nova CRLV |
| `cc_ibc` | `fabric/chaincode/cc_ibc` | Módulo IBC do Fabric: envia o pacote e guarda o ack ou o timeout |
| Relayer | `relayer/` | Leva o pacote ao `DetranEmissor` e o ack (ou o timeout) de volta |
| Oráculo emissor | `credenciais/src/bin/oraculo.rs` | Escuta `EmissaoSolicitada`, revoga, emite e chama `confirmarEmissao` |
| Backend do front | `frontend/src/escuta.js` | Escuta `AckRecebido` e `PacoteTimeout` e conclui ou reenvia |

## Subir parte por parte

Com a [autenticação](../autenticacao/README.md#subir-parte-por-parte) no ar:

```bash
make indy-deploy-ibc          # IBCHandler e contratos IBC na Indy-Besu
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
export FABRIC_LOGGING_SPEC=ERROR
./fabric/identidades/invocar.sh svc-detran cc_transferencia '{"function":"ConsultarConfig","Args":[]}' query | jq '{portaEmissao, canalEmissao, timeoutPacoteSeg}'
jq -r .detran_emissor indy-besu/deployments/indy_besu.json
make logs-oraculo
make logs-relayer
curl -s http://127.0.0.1:50000/api/transferencias/escuta | jq
```

## Fluxo pelo terminal

A partir de um pedido em `AGUARDANDO_PAGAMENTO` (ver o
[fluxo da autenticação](../autenticacao/README.md#fluxo-pelo-terminal)):

```bash
export FABRIC_LOGGING_SPEC=ERROR   # sem os logs do gRPC do peer
INVOCAR=./fabric/identidades/invocar.sh
INDY_RPC=http://127.0.0.1:8645
EMISSOR="$(jq -r .detran_emissor indy-besu/deployments/indy_besu.json)"
CANAL="$($INVOCAR svc-detran cc_transferencia '{"function":"ConsultarConfig","Args":[]}' query | jq -r .canalEmissao)"
PEDIDO="$($INVOCAR svc-detran cc_transferencia '{"function":"ListarPedidos","Args":[]}' query |
	jq -r --arg p "$PLACA" '[.[] | select(.placa == $p and .estado == "AGUARDANDO_PAGAMENTO")][0].id')"

# pagamento simulado: envia o SolicitaEmissaoCRLV e o pedido vai a AGUARDANDO_CRLV
$INVOCAR svc-detran cc_transferencia "{\"function\":\"SimularPagamento\",\"Args\":[\"$PEDIDO\"]}"
SEQ="$($INVOCAR svc-detran cc_transferencia "{\"function\":\"ConsultarPedido\",\"Args\":[\"$PEDIDO\"]}" query | jq -r .seqEmissao)"

# na Indy-Besu: 0 = nao chegou, 1 = PENDENTE (com o oraculo), 2 = CONFIRMADA
cast call "$EMISSOR" "situacao(string)(uint8)" "$PEDIDO" --rpc-url "$INDY_RPC"

# no Fabric: PENDENTE, ACK (com a nova CRLV) ou TIMEOUT
$INVOCAR svc-detran cc_ibc "{\"function\":\"QueryAck\",\"Args\":[\"emissao\",\"$CANAL\",\"$SEQ\"]}" query |
	jq '.estado, (.ack // "" | @base64d)'

# com o front no ar o backend conclui sozinho; sem ele:
$INVOCAR svc-detran cc_transferencia "{\"function\":\"ConcluirTransferencia\",\"Args\":[\"$PEDIDO\"]}"

$INVOCAR svc-detran cc_transferencia "{\"function\":\"ConsultarPedido\",\"Args\":[\"$PEDIDO\"]}" query | jq '{estado, crlvAnterior, crlvNova}'
$INVOCAR svc-detran cc_veiculo "{\"function\":\"GetVeiculo\",\"Args\":[\"$PLACA\"]}" query | jq '{didProprietario, vcCRLVID, situacao}'
curl -s http://127.0.0.1:8080/emitidas | jq '.[] | select(.tipo == "CRLV") | {id, carteira, revogada}'
```

Se o pacote expirar (`QueryAck` em `TIMEOUT`), o mesmo pedido de emissão vai de novo com
outra sequência; o backend do front faz isso sozinho pelo evento `PacoteTimeout`:

```bash
$INVOCAR svc-detran cc_transferencia "{\"function\":\"ReenviarEmissao\",\"Args\":[\"$PEDIDO\"]}"
```

## Garantias

| Situação | O que acontece |
|---|---|
| Oráculo fora do ar | O pedido fica `PENDENTE` no `DetranEmissor`; ao voltar, o oráculo lê os eventos desde o bloco 0 e emite |
| Falha ou impedimento no oráculo (ex.: carteira do comprador faltando) | Só aquele pedido espera (3 s, 6 s, 12 s... até 60 s) com `AVISO ao Detran` no log; os outros seguem; a CRLV anterior não é revogada antes de a carteira existir |
| Front fora do ar quando o ack chega | Ao voltar, o backend conclui os pedidos em `AGUARDANDO_CRLV` |
| Pacote expirado (relayer parado) | `ReenviarEmissao` manda o mesmo pedido de novo; o timeout prova que o anterior não chegou, então não há emissão duplicada |

O timeout do pacote é de 86400 s (`TIMEOUT_PACOTE_SEG` no `configurar-processo`).

## Testes

| Alvo | O que cobre | Precisa no ar |
|---|---|---|
| `cd contratos/detran-emissor && forge test` | `DetranEmissor`: ack adiado, confirmação, sem recusa por regra de negócio, pacote com defeito, canal | nada |
| `make teste-canal-emissao` | Pacotes direto pelo `cc_ibc`: ack adiado, CredDef desconhecida aceita, pedido repetido recusado | até `channel-emissao` (para o relayer em container durante o teste) |
| `make teste-oraculo` | Oráculo: emissão, oráculo fora do ar, comprador sem carteira sem segurar outro pedido | até `channel-emissao`, `up-servico`, `up-oraculo` (para o relayer em container) |
| `make fluxo-execucao` | AuthN/Z, pagamento, emissão e conclusão de ponta a ponta, revenda pelo novo dono e auditoria de privacidade | até `up-relayer` (com ou sem o front) |
| `make teste-reenvio-emissao` | Pacote expirado reenviado e transferência concluída, com uma emissão só | tudo (com ou sem o front) |
| `make fluxo-front` | O mesmo fluxo pela API do front, concluído pelo backend | `make up` |
| `make fluxo-garantias` | Oráculo fora do ar, front fora do ar e pacote expirado, todos concluindo, e auditoria | `make up` |

## Derrubar

```bash
make down
```
