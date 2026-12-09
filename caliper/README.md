# Caliper no DETRAN

Benchmarks do DETRAN com Hyperledger Caliper 0.7.1 em container temporário
(Node 22.19.0, npm 11.5.1). Cada cenário é uma pasta de `caliper/` com o mesmo
`make`; o código comum fica em `caliper/comum/`. Os cenários não iniciam as chains.

| Cenário | Mede |
|---|---|
| `smoke` | Consultas somente leitura no `cc_transferencia` (`smoke`; `consultas` com `BENCH=consultas PEDIDO_ID=TRF-...`) |
| `pagamento` | Fabric → relayer → XRPLEVM → ACK no Fabric, direto pelo `cc_ibc` |
| `authnz` | Verificação no serviço (atestados) e `SolicitarTransferencia` com as provas das carteiras já prontas (geradas por worker antes de cada rodada, fora da medição); o endosso só confere a assinatura dos atestados |
| `emissao` | Pedido já pago → `RegistrarPagamento` → CRLV emitida na Indy-Besu (ack) → `ConcluirTransferencia` → `CONCLUIDO` |
| `fluxo` | AuthN/Z → pagamento pelo `cc_transferencia` → ack da XRPLEVM → emissão → `CONCLUIDO`, com o tempo de cada etapa |

## Executar

Com o DETRAN já ativo (`make up` na raiz), execute a partir da raiz de `detran/`:

```bash
source .tools/ativar

cd caliper

make up caliper-<cenario>

make test caliper-<cenario>
```

| Comando dentro de `caliper/` | O que faz |
|---|---|
| `make up caliper-<cenario>` | Constrói a imagem e faz a preparação do cenário, fora da medição. |
| `make test caliper-<cenario>` | Roda as rodadas do cenário. Não repete a preparação. |
| `make clean caliper-<cenario>` | Remove configurações e agregados temporários de `.runtime/`. |
| `make test caliper-smoke` | Conexão e identidade: 5 consultas `ConsultarConfig`. |
| `make test caliper-smoke BENCH=consultas PEDIDO_ID=TRF-...` | `ConsultarPedido` a 1, 5 e 10 rps em um pedido existente. |

| Cenário | `make up` prepara | `make test` também |
|---|---|---|
| `pagamento` | Contas exclusivas e saldo na XRPLEVM | Libera o `cc_ibc` como remetente do `fabric-events`, recupera reservas anteriores e, ao sair (inclusive com falha), restaura só o `cc_transferencia` |
| `authnz` | Um par vendedor/comprador livre por transação | - |
| `emissao` | Um pedido **pago** por transação: par, AuthN/Z, VP do comprador, `EnviarPagamento` e ack `success` | Front sem a escuta |
| `fluxo` | Um par vendedor/comprador livre por transação | Front sem a escuta |

Para repetir, altere os parâmetros e rode `make up` e `make test` de novo: o `make up` só
completa o que falta (contas, pares ou pedidos). Repita `make up` também se mudar o código.
Não há container Caliper permanente nem necessidade de `make down` entre rodadas.

As ferramentas de `.tools/` precisam estar no PATH do terminal atual. A execução
usa rede host no Linux, Fabric em `localhost:7012`, RPC EVM do observador XRPLEVM
em `localhost:8545` e o serviço de credenciais em `localhost:8080`. O canal IBC do
pagamento é descoberto pelo path do relayer; os certificados Fabric são montados
somente para leitura.

### Front sem a escuta

A escuta do front registra os pagamentos e conclui os pedidos sozinha ao ouvir os acks.
Nos cenários `emissao` e `fluxo` só o conector do Caliper pode fazer isso (sem transação
duplicada nem conflito MVCC): o `make up` e o `make test` desses cenários recriam o front
no ar com `FRONT_ESCUTA=desligada`. O front e o dashboard continuam disponíveis; para
religar a escuta, rode `make up-front` na raiz. Com a escuta ligada, pedidos preparados
pelo `emissao` são concluídos pelo front e saem da rodada seguinte.

## Pares e pedidos preparados

`comum/scripts/preparar-pares.sh <cenario> <N>` cria, pelo mesmo `cadastro_inicial.sh` do
`make up`, pares `bench-<cenario>-v0001`/`-c0001`, ... com carteira e CNH, saldo na
XRPLEVM e um veículo do vendedor com CRLV (placa com as três letras do cenário, como
`AUT0A01`). O estado fica em `<cenario>/.runtime/pares.json`:

| Estado | Significado |
|---|---|
| `livre` | O veículo é do vendedor e não tem pedido aberto no `cc_veiculo` (`authnz`, `fluxo`) |
| `pagando` / `pago` | Pedido aberto e pago na preparação do `emissao`, aguardando o ack / com ack `success` |
| `usado` | Consumido por uma rodada ou inválido no ledger; nunca volta |

Um par é marcado antes do uso; depois da rodada entra um par novo no lugar. Numa rede
nova, o `make up` do cenário confere tudo no ledger e recria o que for preciso. Cada
emissão gasta uma credencial do registro de revogação da CRLV (capacidade de 1000 por
rede), e cada par, duas da CNH e uma da CRLV.

## Parâmetros

Edite o `test-params.json` do cenário. `configs` define a execução; `metrics` seleciona
os dados dos relatórios próprios. Alterar apenas o JSON não exige reconstruir a imagem.

### `authnz`, `emissao` e `fluxo`

| Campo em `configs` | Função |
|---|---|
| `workers` | Executores simultâneos. |
| `rodadas` | Lista de `{tps, tx}`: uma rodada `fixed-rate` por item, na ordem; `tx` múltiplo de `workers`. A preparação cria a soma dos `tx`. |
| `valorVeiculo` | Valor do veículo no pedido, inteiro em string (unidades mínimas da XRPLEVM). |
| `servicoUrl` | Serviço de credenciais (provas e VP do pagamento). |
| `timeoutMs` | Prazo das chamadas ao Gateway e ao serviço. |
| `filaTimeoutMs` | (`emissao`, `fluxo`) Prazo para obter a fila de envio do canal. |
| `ackTimeoutMs` | (`emissao`, `fluxo`) Prazo local de espera de cada ack; vencido, a transação falha com `PRAZO_LOCAL`. |
| `consultaAckMs` | (`emissao`, `fluxo`) Intervalo da consulta de reserva ao `QueryAck` quando o evento não chega. |

Com 4 workers e `fixed-rate`, cada worker envia a `tps / workers`: em taxas baixas as
transações saem em rajadas de `workers`.

### `pagamento`

Edite [pagamento/test-params.json](pagamento/test-params.json).

| Campo em `configs` | Função |
|---|---|
| `txNumber` | Total solicitado de pagamentos na rodada. Use múltiplo de `workers`: o Caliper divide igualmente e arredonda para baixo. |
| `workers` | Executores simultâneos, com uma conta exclusiva por worker. |
| `accounts` | Contas remetentes disponíveis: de 1 a 100, sempre `accounts >= workers`. |
| `receiver` | Endereço EVM destinatário; `null` usa Bob. |
| `initialBalanceXrp` | Saldo alvo por conta na preparação; não retira saldo excedente. |
| `amountXrp` | Valor de cada pagamento. Valores XRP são strings decimais. |
| `rpcUrl`, `chainId` | RPC EVM e chain ID da XRPLEVM. |
| `gasLimit` | Limite de gas EVM por pagamento. |
| `ibcTimeoutSeconds` | Timeout do pacote IBC. |
| `ackTimeoutSeconds` | Prazo local de observação do ACK, menor que o timeout IBC. |
| `fabricQueueTimeoutSeconds` | Prazo para obter acesso ao envio Fabric. |
| `pollIntervalMs` | Intervalo das consultas ao ACK. |
| `rpcTimeoutMs` | Prazo das chamadas RPC e Gateway. |

As contas ficam em `pagamento/.runtime/payment-accounts.json`.

## Métricas

TPS = transações com sucesso ÷ janela (do início da primeira ao fim da última transação);
razão de vazão = TPS ÷ taxa de envio medida; razão de sucesso = sucessos ÷ finalizadas.

Vazão em regime = sucessos concluídos entre 10% e 90% da rodada (ordenados pelo fim) ÷
duração desse trecho, sem a rampa do início nem a drenagem do fim (precisa de 10 sucessos);
a razão em regime divide pela taxa de envio medida. Com latência de ~20 s, rodadas curtas
são quase só rampa: use pelo menos 60 tx. O mesmo cálculo sai por etapa, em
`regime_etapas`, para cada horário `<etapa>_em` gravado (no `fluxo`:
`ack_pagamento_commit_em`, `ack_pagamento_ack_em`, `emissao_commit_em`, `emissao_ack_em`).

### Etapas dos cenários de pedido

Cada transação grava o tempo de cada etapa em `<etapa>_ms`; o resumo dá média, mediana,
p95 e p99 das transações com sucesso.

| Etapa | Cenário | O que mede |
|---|---|---|
| `pedidos`, `provas` | `authnz` | Pedidos de prova e geração das provas antes da rodada: só informação, fora do `total` |
| `verificar` | `authnz`, `fluxo` | `POST /verificar` das duas provas no serviço (em paralelo), que devolve os atestados |
| `endosso`, `commit` | `authnz` | `SolicitarTransferencia`: endosso (confere os atestados, sem chamar o serviço) e commit |
| `provas`, `solicitar` | `fluxo` | Provas das duas carteiras; `SolicitarTransferencia` até o commit |
| `ler_pedido` | `fluxo` | Consulta do pedido antes da VP |
| `vp` | `fluxo` | VP do pagamento assinada pela carteira do comprador |
| `fila_pagamento`, `enviar` | `fluxo` | Espera da fila do canal de pagamento; `EnviarPagamentos` (VPs que chegam juntas, em lote; tamanho em `lote_enviar`) até o commit |
| `ack_pagamento` | `fluxo` | Do commit do envio até o ack da XRPLEVM no Fabric |
| `fila_emissao`, `registrar` | `emissao`, `fluxo` | Espera da fila do canal de emissão; `RegistrarPagamentos` (envia os pedidos de emissão, em lote; tamanho em `lote_registrar`) |
| `emissao` | `emissao`, `fluxo` | Até o ack do `DetranEmissor` no Fabric: CRLV emitida |
| `concluir` | `emissao`, `fluxo` | `ConcluirTransferencia` até `CONCLUIDO` |
| `sistema` | `fluxo` | `total` sem `provas` e `vp` (tempo do cliente na carteira) |

Provas AnonCreds e assinatura da VP são tempo do cliente na carteira e ficam fora da medida do sistema:
no `authnz` elas são geradas antes da rodada, e no `fluxo` o `sistema` desconta as duas do `total`.

Os envios de pacote (`EnviarPagamentos`, `RegistrarPagamentos`) passam um lote de cada vez por
canal (`.runtime/fabric-send-channel-N.lock/`); a espera fica em `fila_*`. A chegada dos
acks é observada pelos eventos `AckRecebido`/`PacoteTimeout` do `cc_ibc`.

Falhas ficam como `erro_<etapa>` com o código do motivo, nunca a mensagem: o do chaincode
(ex.: `PROVA_RECUSADA`), o de validação do commit (ex.: `MVCC_READ_CONFLICT`), `SERVICO`
(serviço de credenciais), `FILA`, `TIMEOUT_EMISSAO`/`TIMEOUT_ACK_PAGAMENTO` (pacote
expirado, sem reenvio) ou `PRAZO_LOCAL`.

### `pagamento`

Em `metrics`, `true` habilita e `false` desabilita a exportação da métrica nos
JSON/JSONL. As verificações de pagamento e segurança permanecem ativas.

| Campo | Dado registrado |
|---|---|
| `preparationLatency` | Tempo de preparação e assinatura da VP. |
| `fabricQueueLatency` | Espera na fila de envio Fabric. |
| `fabricCommitLatency` | Tempo do envio até confirmar o commit Fabric. |
| `ackLatency` | Tempo do envio até observar resultado final no Fabric. |
| `throughput` | Pagamentos bem-sucedidos/s, incluindo a fila na janela observada. |
| `paymentResults` | Resultados e falhas. |
| `gasUsed` | Gas EVM usado, recebido no ACK. |
| `ackQueryCount` | Quantidade de consultas ao ACK. |
| `identifiers` | IDs, hashes, nonce, contas e worker. |
| `mean`, `median`, `p95`, `p99` | Estatísticas das latências habilitadas. |
| `resources.cpu`, `resources.memory` | CPU e memória por container, habilitadas independentemente. |

A latência até ACK engloba Fabric, relayer e XRPLEVM; não mede separadamente
latência ou TPS interno da XRPLEVM. `envio_ate_ack_ms` inclui resultados finais
com falha; `envio_ate_ack_success_ms` considera apenas `success` e exige
`ackLatency` e `paymentResults` ativos. Prazo local excedido não entra nessas
distribuições. A observação depende do intervalo de polling.

### Recursos

`metrics.resources` (no `smoke` vem desligado): `intervalSeconds` define o
intervalo alvo de coleta (mínimo 1 s); `containers` recebe nomes/IDs Docker, e `[]`
monitora todos os containers ativos. Com CPU e memória em `false`, a coleta não roda.
CPU/memória são coletadas no host via `docker stats` e representam os **containers**,
não a máquina inteira, incluindo inicialização e relatórios.

### Ao vivo

Com a observabilidade no ar (`make up-observabilidade` na raiz), cada rodada de
`pagamento`, `authnz`, `emissao` e `fluxo` também envia ao Pushgateway
(`CALIPER_PUSHGATEWAY`, padrão `http://127.0.0.1:9191`; vazio desliga) a cada 2 s e no
fim de cada rodada:

| Métrica | Rótulos |
|---|---|
| `detran_caliper_enviadas_total` | `cenario`, `run`, `worker`, `rodada` |
| `detran_caliper_finalizadas_total` | os mesmos e `resultado` (`success` ou `erro_<etapa>`) |
| `detran_caliper_latencia_segundos` (histograma, só sucessos) | os mesmos e `etapa` (`total` e as etapas da tabela acima) |

Os totais finais batem com os resumos da rodada; o p95 por histograma é aproximado pelo
balde. Sem o Pushgateway, a rodada segue só com os relatórios. O dashboard do front
(`/dashboard`) mostra a última execução de cada cenário. Veja o
[hands-on da observabilidade](../docs/handson/observabilidade.md).

## Workers e recuperação do `pagamento`

Os workers serializam **envio → commit Fabric** pelo bloqueio
`.runtime/fabric-send-channel-N.lock/`. Depois liberam o envio e aguardam ACKs
em paralelo. Cada worker mantém no máximo um pagamento pendente.

Preparo e fila são medidos separadamente da latência após envio. Esse controle
evita disputa entre os workers pela sequência do canal IBC, mas operações do
relayer ou de outros emissores ainda podem causar conflitos MVCC.

Resultados incertos preservam reservas `inflight-*` e, quando necessário, o
bloqueio de envio. Antes da próxima rodada, a recuperação libera apenas execuções
com ACK `success` ou `reverted`, ID/hash/canal correspondentes, chain ID correto
e nonce consumido confirmado na XRPLEVM. Casos pendentes, ausentes, rejeitados,
com erro/timeout ou divergentes continuam bloqueados. Não há reenvio automático.

**Não apague reservas para forçar um teste:** prazo local excedido não cancela o
pagamento, e timeout IBC não revoga a assinatura EVM. `.runtime/run.lock` impede
rodadas simultâneas; um lock residual só deve ser removido após confirmar que
não existe executor ativo.

## Resultados e limpeza

Cada rodada cria `<cenario>/results/AAAA-MM-DD_HH-MM-SS-microssegundos/` com os
resultados da execução.

| Arquivo | Conteúdo |
|---|---|
| `test-params.json` | Cópia dos parâmetros usados na execução. |
| `<bench>-<run>.html` | Relatório padrão do Caliper: sucessos, falhas, taxa de envio, vazão e latências mínima/máxima/média. Pode ser aberto no navegador. |
| `<cenario>-<run>-worker-<n>.jsonl` | Uma linha por operação de cada worker, com tempos por etapa, resultado e motivo. |
| `<cenario>-<run>-summary.json` | Resumo por rodada: contagens, motivos, TPS, vazão em regime (total e por etapa), razões de vazão e de sucesso e latências por etapa (no `pagamento`, as métricas habilitadas). |
| `<bench>-<run>-recursos.jsonl` | Amostras de CPU/memória por container. |
| `<bench>-<run>-recursos-summary.json` | Médias, máximos e erros de coleta de recursos. |

Ao fim de cada rodada dos cenários de pedido, uma tabela com o mesmo resumo sai no
terminal. O HTML é gerado pelo Caliper e mantém suas métricas independentemente dos
seletores de `metrics`; TPS no HTML tem uma casa decimal, e os JSONs preservam maior
precisão.

Cada cenário tem seus próprios `results/` e `.runtime/`.
`make clean caliper-<cenario>` remove apenas `.runtime/fabric.json`,
`.runtime/<cenario>.json`, `.runtime/test-params.json` e
`.runtime/vazao-*-worker-*.json`. Preserva contas, pares, chaves, reservas, bloqueios de
envio, resultados e imagem Docker. Recusa a limpeza quando `run.lock` existe.
As carteiras `bench-*` ficam em `credenciais/dados/carteiras/` e aparecem no front.

## Novo cenário

Crie `caliper/<cenario>/` com `src/` e `test-params.json`. Opcionais:
`src/connectors/<cenario>.js` (sem ele, o adaptador Fabric do Caliper),
`src/benchmarks/<bench>.yaml`, `scripts/antes-rodada.sh` e `scripts/depois-rodada.sh`
(no container, sob o `run.lock`), e `make/up.sh`, `make/test.sh` e `make/clean.sh`
(no host). Sem eles, `up` só constrói a imagem, `test` roda o benchmark de mesmo
nome e `clean` limpa `.runtime/`. Depois de mudar código, rode `make up` de novo
para reconstruir a imagem.

Um cenário de pedido reaproveita `comum/src/lib/conector.js` (`ConectorPedidos`, com
`operacao(par, registro)`), as etapas de `comum/src/lib/etapas.js` (`autorizar`,
`pagar`, `executar`), `comum/scripts/preparar-pares.sh`, `preparar-rodadas.js` e
`resumir.js`, como `authnz`, `emissao` e `fluxo`.
