<div align="center" id="topo">

# <code><strong>POC Detran <br> Indy-Besu ⇄ Fabric ⇄ XRPL</strong></code>

<!-- Badges -->
[![Python Usage](https://img.shields.io/badge/Python-3.12+-blue?style=for-the-badge&logo=python)]()
[![Go Version](https://img.shields.io/badge/Go-1.26-00ADD8?style=for-the-badge&logo=go)]()
[![Rust](https://img.shields.io/badge/Rust-1.99-000000?style=for-the-badge&logo=rust)]()

[![Node](https://img.shields.io/badge/Node.js-20-339933?style=for-the-badge&logo=node.js)]()
[![Docker Compose](https://img.shields.io/badge/Docker_Compose-2.20-2496ED?style=for-the-badge&logo=docker)]()


[![Fabric Version](https://img.shields.io/badge/Fabric-3.1.1-orange?style=for-the-badge)]()
[![Fabric CA](https://img.shields.io/badge/Fabric_CA-1.5.13-orange?style=for-the-badge)]()
[![Besu](https://img.shields.io/badge/Besu-26.7.1-2C3E50?style=for-the-badge)]()


[![Status](https://img.shields.io/badge/Status-Em%20Andamento-yellow?style=for-the-badge)]()
<!-- ![Versão](https://img.shields.io/badge/Vers%C3%A3o-0.1.0-blue?style=for-the-badge) -->
</div>

---

## 🎬 Demonstração

https://github.com/user-attachments/assets/50f4e7d0-83d2-4a83-bd1f-cb3ab2f0ebe8

[Baixar o vídeo](docs/video_ssiripple.mp4)

---

# 📑 Índice

- [📁 Estrutura do Projeto](#-estrutura-do-projeto)
- [🧬 Dependências de Terceiros](#-dependências-de-terceiros)
- [🚀 Instalação](#-instalação)
- [▶ Como Executar](#-como-executar)
- [🖥 Transferência pela interface](#-transferência-pela-interface)
- [📊 Benchmarks e observabilidade](#-benchmarks-e-observabilidade)
- [🔧 Hands-on](#-hands-on)
- [📄 Código-fonte](#-código-fonte)

---

# 📁 Estrutura do Projeto

```text
IC_Detran/
├── fabric/                    # Orquestrador Python + rede DetranNetwork
│   ├── main.py / src/         # Sobe/derruba a rede a partir de YAML
│   ├── project_config/        # detran_BFT.yaml
│   ├── chaincode/
│   │   ├── cc_veiculo/        # Registro de veículos, reserva e troca de dono
│   │   ├── cc_transferencia/  # Pedido de transferência, provas e execução do contrato
│   │   ├── cc_ibc/            # Módulo IBC do Fabric (emissão da CRLV e pagamento)
│   │   └── processo/          # Tipos e funções comuns aos chaincodes
│   ├── identidades/           # svc-detran, invocar.sh, configurar_processo.sh, cadastro_inicial.sh
│   ├── dados_iniciais/        # Clientes e veículos já cadastrados (CSV)
│   ├── cmd/gen-fabric-config/ # Artefatos do Fabric para o relayer
│   └── scripts/               # Scripts .sh da rede (set_env, ledger_cli, ...)
├── indy-besu/                 # Docker do nó Besu com os contratos Indy
├── xrplevm/                   # Pagamento na XRPLEVM (nó do submódulo xrplevm-module)
│   └── scripts/               # create_vp.py, financiar_carteiras.sh, autorizar_client_fabric.sh
├── credenciais/               # Serviço AnonCreds e oráculo emissor em Rust
│   ├── src/bin/               # servico, oraculo, detran, carteira, did
│   ├── scripts/test/          # teste_servico.sh, teste_emissao.sh
│   └── dados/                 # Artefatos do Detran e carteiras de teste (runtime)
├── frontend/                  # UI web (:50000)
│   └── dashboard/             # Dashboard da observabilidade (/dashboard)
├── contratos/
│   ├── detran-emissor/        # DetranEmissor: app IBC da emissão da CRLV na Indy-Besu
│   └── scripts/               # Deploy dos contratos na Indy-Besu
├── relayer/                   # yui-relayer com as chains Fabric, Indy-Besu e XRPLEVM
│   ├── configs/path/          # Paths Fabric <-> Indy e XRPLEVM <-> Fabric 
│   ├── docker/                # Relayers em container
│   └── scripts/
│       ├── fabric_indy/       # Handshake, channels 
│       └── xrpl_fabric/       # Handshake, channel 
├── caliper/                   # Benchmarks (Caliper): smoke, pagamento, authnz, emissao e fluxo
│   └── comum/                 # Base comum: imagem, conectores, etapas, pares e métricas ao vivo
├── observabilidade/           # Prometheus, Pushgateway e CPU/memória por container
├── src_codes/                 # Submódulos de terceiros
├── docs/
│   ├── diagrams/              # Diagramas em mermaid
│   ├── svgs/                  # Diagramas renderizados
│   └── handson/               # Execução parte por parte e testes
└── Makefile                   # Orquestra subida, testes e limpeza
```

[⬆ Voltar ao topo](#topo)

---

# 🧬 Dependências de Terceiros

O código de terceiros fica em [`src_codes/`](src_codes/), a maior parte como submódulos git:

| Projeto | Uso |
|---|---|
| [`indy-besu`](https://github.com/hyperledger/indy-besu) | Contratos Indy do genesis e o VDR em Rust usado pelo serviço de credenciais |
| [`yui-ibc-solidity`](https://github.com/hyperledger-labs/yui-ibc-solidity) | Contratos IBC implantados na Indy-Besu |
| [`yui-relayer`](https://github.com/brunolima2696/yui-relayer) | Base do relayer (`yrly`) |
| [`ethereum-ibc-relay-chain`](https://github.com/RianValcanaia/ethereum-ibc-relay-chain) | Chain Ethereum/Besu do relayer |
| [`besu-ibc-relay-prover`](https://github.com/RianValcanaia/besu-ibc-relay-prover) | Prover do light client da Besu |
| [`ibc-hd-signer`](https://github.com/datachainlab/ibc-hd-signer) | Assinatura das transações do relayer na Besu |
| [`xrplevm-module`](https://github.com/brunolima2696/xrplevm-module) | XRPL EVM sidechains locais com o módulo `fabric-events` (pagamento) |
| [`openzeppelin-contracts`](https://github.com/OpenZeppelin/openzeppelin-contracts) / [`forge-std`](https://github.com/foundry-rs/forge-std) | Dependências dos contratos Solidity |

Bibliotecas principais: `indy-credx 1.1.1` (AnonCreds), `@hyperledger/fabric-gateway 1.7.1` (front), `fabric-contract-api-go v2` (chaincodes).

[⬆ Voltar ao topo](#topo)

---

# 🚀 Instalação

## Pré-requisitos

- Docker + Docker Compose v2
- Python 3.10+ com `venv` (no Ubuntu, o pacote `python3-venv`)
- `curl`
- Rust (a versão é fixada em `credenciais/rust-toolchain.toml`)

Foundry (`forge`/`cast`), Go, Node.js, `jq` e `yq` vêm em versões fixas pelo `make env`
(baixados para `.tools/`), junto com o `.venv` dos scripts Python. 

```bash
make env
source .tools/ativar
```

### Clonar

```bash
git clone --recurse-submodules https://github.com/mauriciopillon/detranSSIRipple
```

[⬆ Voltar ao topo](#topo)

---

# ▶ Como Executar

Antes de subir, confira com `docker ps` que nenhum ambiente anterior está no ar.

## Subir

```bash
make up
```

Sobe, nesta ordem, a Indy-Besu, a rede Fabric, os contratos IBC e o `DetranEmissor` na
Indy-Besu, o channel da emissão entre as duas chains, a XRPLEVM e o channel do pagamento, o
serviço de credenciais, o cadastro inicial (com saldo na XRPLEVM para os clientes), o
oráculo emissor do Detran, os relayers da emissão e do pagamento e o front. Na primeira vez
demora mais: compila a XRPLEVM e gera as imagens do serviço de credenciais, do relayer e do
front.

Com tudo no ar, o front fica em **http://localhost:50000**.

Opcionalmente, a observabilidade (métricas das redes e o dashboard em
http://localhost:50000/dashboard/):

```bash
make up-observabilidade
```

## Derrubar

```bash
make down
make down-observabilidade   # se estiver no ar
```

[⬆ Voltar ao topo](#topo)

---

# 🖥 Transferência pela interface

O `make up` sobe a rede sem clientes nem veículos. Para ter dados de exemplo, rode
`make cadastro-inicial` depois do `make up`: ele lê [`fabric/dados_iniciais/`](fabric/dados_iniciais/)
e cadastra 10 clientes com carteira e CNH (`clientes.csv`), cada um com 100000 XRP na XRPLEVM, e
10 veículos com a CRLV na carteira do proprietário (`veiculos.csv`).

Em http://localhost:50000.

[⬆ Voltar ao topo](#topo)

---

# 📊 Benchmarks e observabilidade

Os benchmarks ficam em [`caliper/`](caliper/README.md), um cenário por pasta, com o mesmo
`make up caliper-<cenario>` (preparação fora da medição) e `make test caliper-<cenario>`:

| Cenário | Mede |
|---|---|
| `smoke` | Consultas somente leitura no `cc_transferencia` |
| `pagamento` | Pagamento direto pelo `cc_ibc` até o ack da XRPLEVM |
| `authnz` | Provas das carteiras, verificação no serviço e `SolicitarTransferencia` |
| `emissao` | Pedido pago até a CRLV emitida e `CONCLUIDO` |
| `fluxo` | Da AuthN/Z ao `CONCLUIDO`, com o tempo de cada etapa |

Com `make up-observabilidade`, o Prometheus acompanha as redes (Fabric, Indy-Besu e
XRPLEVM) e o consumo de cada container, e cada rodada do Caliper envia suas métricas ao
vivo. O dashboard do front, em http://localhost:50000/dashboard/, reúne altura e TPS das
redes, TPS, razões de vazão e de sucesso e p95 por etapa de cada cenário, e CPU e memória
por componente. Passo a passo no [hands-on da observabilidade](docs/handson/observabilidade.md).

[⬆ Voltar ao topo](#topo)

---

# 🔧 Hands-on

Subida parte por parte, uso pelo terminal e testes de cada fluxo:

- [Autenticação (AuthN/Z)](docs/handson/autenticacao.md)
- [Pagamento](docs/handson/pagamento.md)
- [Execução do contrato](docs/handson/execucao-contrato.md)
- [Observabilidade e benchmarks](docs/handson/observabilidade.md)

[⬆ Voltar ao topo](#topo)

---

## 📄 Código-fonte

🔗 [https://github.com/cosmosYUI/detran](https://github.com/cosmosYUI/detran)

[⬆ Voltar ao topo](#topo)
