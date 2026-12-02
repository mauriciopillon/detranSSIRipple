# Caliper no DETRAN

Benchmarks do DETRAN com Hyperledger Caliper 0.7.1 em container temporário
(Node 22.19.0, npm 11.5.1). Cada cenário é uma pasta de `caliper/` com o mesmo
`make`; o código comum fica em `caliper/comum/`. Os cenários não iniciam as chains.

| Cenário | Mede |
|---|---|
| `pagamento` | Fabric → relayer → XRPLEVM → ACK no Fabric, direto pelo `cc_ibc` |
| `smoke` | Consultas somente leitura no `cc_transferencia` (`smoke`; `consultas` com `BENCH=consultas PEDIDO_ID=TRF-...`) |

## Executar

Com o DETRAN já ativo, incluindo canais IBC, client autorizado e relayers,
execute a partir da raiz de `detran/`:

```bash
source .tools/ativar

cd caliper

make up caliper-pagamento

make test caliper-pagamento
```

| Comando dentro de `caliper/` | O que faz |
|---|---|
| `make up caliper-pagamento` | Constrói a imagem, prepara as contas e completa seus saldos. |
| `make test caliper-pagamento` | Libera o `cc_ibc` como remetente do `fabric-events`, recupera reservas anteriores, roda uma rodada completa e, ao sair (inclusive com falha), restaura só o `cc_transferencia`. Não repete a preparação. |
| `make clean caliper-pagamento` | Remove configurações e agregados temporários de `.runtime/`. |
| `make test caliper-smoke` | Conexão e identidade: 5 consultas `ConsultarConfig`. |
| `make test caliper-smoke BENCH=consultas PEDIDO_ID=TRF-...` | `ConsultarPedido` a 1, 5 e 10 rps em um pedido existente. |

Para repetir, altere os parâmetros e rode `make test` novamente. Repita `make up`
se mudar o código, aumentar contas ou precisar completar saldo. Não há container
Caliper permanente nem necessidade de `make down` entre rodadas.

As ferramentas de `.tools/` precisam estar no PATH do terminal atual. A execução
usa rede host no Linux, Fabric em `localhost:7012` e RPC EVM do observador XRPLEVM
em `localhost:8545`. O canal IBC é descoberto pelo path do relayer; os certificados
Fabric são montados somente para leitura.

## Novo cenário

Crie `caliper/<cenario>/` com `src/` e `test-params.json`. Opcionais:
`src/connectors/<cenario>.js` (sem ele, o adaptador Fabric do Caliper),
`src/benchmarks/<bench>.yaml`, `scripts/antes-rodada.sh` e `scripts/depois-rodada.sh`
(no container, sob o `run.lock`), e `make/up.sh`, `make/test.sh` e `make/clean.sh`
(no host). Sem eles, `up` só constrói a imagem, `test` roda o benchmark de mesmo
nome e `clean` limpa `.runtime/`. Depois de mudar código, rode `make up` de novo
para reconstruir a imagem.

## Parâmetros

Edite [pagamento/test-params.json](pagamento/test-params.json). `configs` define
a execução; `metrics` seleciona os dados dos relatórios próprios. Alterar apenas
o JSON não exige reconstruir a imagem.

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

`metrics.resources.intervalSeconds` define o intervalo alvo de coleta (mínimo 1 s).
`metrics.resources.containers` recebe nomes/IDs Docker; `[]` monitora todos os
containers ativos. Com CPU e memória em `false`, a coleta de recursos não roda.

CPU/memória são coletadas no host via `docker stats`, mas representam os
**containers**, não a máquina inteira. Incluem inicialização, recuperação e
relatórios, além dos pagamentos. 

A latência até ACK engloba Fabric, relayer e XRPLEVM; não mede separadamente
latência ou TPS interno da XRPLEVM. `envio_ate_ack_ms` inclui resultados finais
com falha; `envio_ate_ack_success_ms` considera apenas `success` e exige
`ackLatency` e `paymentResults` ativos. Prazo local excedido não entra nessas
distribuições. A observação depende do intervalo de polling.

## Workers e recuperação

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

Cada rodada cria `pagamento/results/AAAA-MM-DD_HH-MM-SS-microssegundos/` contendo os resultados do teste da rodada.

| Arquivo | Conteúdo |
|---|---|
| `test-params.json` | Cópia dos parâmetros usados na rodada de teste. |
| `pagamento-<run>.html` | Relatório padrão do Caliper: sucessos, falhas, taxa de envio, vazão e latências mínima/máxima/média. Pode ser aberto no navegador. |
| `pagamento-<run>-worker-<n>.jsonl` | Uma linha por operação de cada worker, com as métricas habilitadas. |
| `pagamento-<run>-summary.json` | Resumo das métricas habilitadas. |
| `pagamento-<run>-recursos.jsonl` | Amostras de CPU/memória por container. |
| `pagamento-<run>-recursos-summary.json` | Médias, máximos e erros de coleta de recursos. |

O HTML é gerado pelo Caliper e mantém suas métricas independentemente dos
seletores de `metrics`. TPS no HTML tem uma casa decimal: valores pequenos podem
aparecer como `0.0`. Os JSONs preservam maior precisão.

Cada cenário tem seus próprios `results/` e `.runtime/`.
`make clean caliper-<cenario>` remove apenas `.runtime/fabric.json`,
`.runtime/<cenario>.json`, `.runtime/test-params.json` e
`.runtime/vazao-*-worker-*.json`. Preserva contas, chaves, reservas, bloqueios de
envio, resultados e imagem Docker. Recusa a limpeza quando `run.lock` existe.
Após limpar, basta um `make test caliper-pagamento` para executar nova rodada, se o ambiente e as contas estiverem preparados.
