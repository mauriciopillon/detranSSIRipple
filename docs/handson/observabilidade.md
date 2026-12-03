[⬅ Voltar ao README](../../README.md)

# Observabilidade e benchmarks

Prometheus, Pushgateway e um coletor de CPU/memória por container acompanham as três
redes e os benchmarks do Caliper, também fora das rodadas. O dashboard do front
(`/dashboard`) mostra tudo junto: altura e TPS de cada rede, a última execução de cada
cenário do Caliper e o consumo de cada componente.

Tudo roda na rede do host e ouve só em `127.0.0.1`. Cada nó das redes publica sua porta
de métricas só para o host local:

| Serviço | Porta |
|---|---|
| Prometheus | 9190 (`PROMETHEUS_PORT`) |
| Pushgateway (métricas do Caliper) | 9191 (`PUSHGATEWAY_PORT`) |
| Recursos (CPU e memória por container) | 8180 (`RECURSOS_PORT`) |
| Fabric `operations` (orderers 0–3, peer0) | 9451–9455 (`operations_port` em `fabric/project_config/detran_BFT.yaml`) |
| Indy-Besu (validadores 0–3) | 9561–9564 (`portas.metricas` em `indy-besu/config/rede.yaml`) |
| XRPLEVM, CometBFT (observador, validadores 0–3) | 26660–26664 (`XRPLEVM_*_METRICAS_PORT`) |

As portas padrão do Prometheus (9090) e do Pushgateway (9091) ficam livres: no servidor,
são do Prometheus de outro projeto e do gRPC da XRPLEVM.

## Subir

Com as redes no ar (`make up`):

```bash
make up-observabilidade
```

Gera o `observabilidade/.runtime/prometheus.yml` a partir da configuração das redes e sobe
o projeto `detran-observabilidade`. Os alvos de uma rede fora do ar só aparecem `DOWN`;
rodar de novo depois de mudar portas recarrega a configuração. O histórico fica no volume
`detran-observabilidade_prometheus`.

Conferir:

```bash
# todos os alvos UP (17: 5 Fabric, 4 Indy-Besu, 5 XRPLEVM, recursos, Pushgateway e o proprio Prometheus)
curl -s http://127.0.0.1:9190/api/v1/targets |
	jq -r '[.data.activeTargets[] | "\(.labels.job):\(.health)"] | group_by(.) | map("\(.[0]) x\(length)") | .[]'

# altura de cada rede
for q in 'max(ledger_blockchain_height{papel="peer"})' 'max(ethereum_blockchain_height)' 'max(cometbft_consensus_height)'; do
	curl -s --data-urlencode "query=$q" http://127.0.0.1:9190/api/v1/query | jq -r --arg q "$q" '"\($q) = \(.data.result[0].value[1])"'
done
```

O coletor `recursos` (`observabilidade/recursos/recursos.py`) substitui o cAdvisor, que não
identifica os containers com o image store do containerd (Docker 29). Ele lê o cgroup v2 de
cada container e o nome pela API do Docker, só para leitura, com os mesmos nomes de
métrica do cAdvisor (`container_cpu_usage_seconds_total`,
`container_memory_working_set_bytes`).

## Dashboard

Em **http://localhost:50000/dashboard/** (link na barra do front):

- **Redes**: altura, TPS nativo, blocos/s e nós no ar de Fabric, Indy-Besu e XRPLEVM.
- **Caliper**: a última execução de cada cenário, com TPS agora (sucessos/s em 10 s), taxa de
  envio, razão de vazão (TPS ÷ envio), razão de sucesso (sucessos ÷ finalizadas), as rodadas
  e o p95 e a média de cada etapa.
- **Gráficos** (5 min, 15 min ou 1 h): TPS por cenário, TPS nativo por rede, CPU e memória
  por componente (Fabric, Indy-Besu, XRPLEVM, relayers, serviço, oráculo e outros).

Os valores se atualizam a cada 3 s e os gráficos a cada 5 s. A página só lê
`/api/dashboard`, que faz consultas fixas ao Prometheus (`PROMETHEUS_URL`); sem a
observabilidade no ar, mostra um aviso.

## Benchmark com o dashboard aberto

Com o dashboard aberto, rode um cenário do [Caliper](../../caliper/README.md):

```bash
source .tools/ativar
cd caliper

# AuthN/Z: um par vendedor/comprador por transacao, preparado fora da medicao
make up caliper-authnz
make test caliper-authnz
```

O log da rodada mostra `Metricas ao vivo em http://127.0.0.1:9191.` e o cenário aparece no
dashboard como "em andamento". No fim, a tabela da rodada no terminal e o resumo em
`authnz/results/<data>/authnz-<run>-summary.json` têm as mesmas contagens e médias do
dashboard.

Para o fluxo inteiro ou só a execução, troque o cenário por `fluxo` ou `emissao`. Esses dois
recriam o front sem a escuta dos acks (`FRONT_ESCUTA=desligada`), porque só o Caliper deve
registrar os pagamentos e concluir os pedidos do benchmark. O dashboard continua no ar;
depois, religue a escuta:

```bash
cd ..
make up-front
```

Os mesmos números pelo Prometheus:

```bash
# finalizadas por cenario e resultado
curl -s --data-urlencode 'query=sum by (cenario, resultado) (detran_caliper_finalizadas_total)' \
	http://127.0.0.1:9190/api/v1/query | jq -r '.data.result[] | "\(.metric.cenario) \(.metric.resultado) \(.value[1])"'

# media de cada etapa do authnz, em segundos
curl -s --data-urlencode 'query=sum by (etapa) (detran_caliper_latencia_segundos_sum{cenario="authnz"}) / sum by (etapa) (detran_caliper_latencia_segundos_count{cenario="authnz"})' \
	http://127.0.0.1:9190/api/v1/query | jq -r '.data.result[] | "\(.metric.etapa) \(.value[1])"'
```

O Pushgateway guarda os dados em memória: cada execução deixa um grupo por worker até ele
reiniciar. O dashboard usa sempre a execução mais recente de cada cenário.

## Derrubar

```bash
make down-observabilidade
```

As redes não dependem da observabilidade: `make down` e `make up` podem rodar com ela no
ar, e os alvos voltam a `UP` quando as redes sobem de novo.
