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

# 📑 Índice

- [📁 Estrutura do Projeto](#-estrutura-do-projeto)
- [🧬 Dependências de Terceiros](#-dependências-de-terceiros)
- [🚀 Instalação](#-instalação)
- [▶ Como Executar](#-como-executar)
- [🖥 Transferência pela interface](#-transferência-pela-interface)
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
├── credenciais/               # Serviço AnonCreds e oráculo emissor em Rust
│   ├── src/bin/               # servico, oraculo, detran, carteira, did
│   ├── scripts/test/          # teste_servico.sh, teste_emissao.sh
│   └── dados/                 # Artefatos do Detran e carteiras de teste (runtime)
├── frontend/                  # UI web (:50000)
├── contratos/
│   ├── detran-emissor/        # DetranEmissor: app IBC da emissão da CRLV na Indy-Besu
│   └── scripts/               # Deploy dos contratos na Indy-Besu
├── relayer/                   # yui-relayer (yrly) com as chains Fabric e Indy-Besu
│   ├── configs/path/          # Paths Fabric ⇄ Indy (emissão e o mock em test/)
│   ├── docker/                # Relayer em container
│   └── scripts/fabric_indy/   # Handshake, channels e testes (test/)
├── src_codes/                 # Submódulos de terceiros (ver abaixo)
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

- Docker + Docker Compose
- Python 3.12+
- Go 1.26+
- Rust (a versão é fixada em `credenciais/rust-toolchain.toml`)
- Node.js 20 (dependências dos contratos do `yui-ibc-solidity`; o front roda em container)
- `jq` e Foundry (`forge` e `cast`, usados no deploy dos contratos na Indy-Besu)

### Clonar

```bash
git clone --recurse-submodules https://github.com/cosmosYUI/detran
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
demora mais: compila o serviço em Rust e a XRPLEVM e gera as imagens do relayer e do front.

Com tudo no ar, o front fica em **http://localhost:50000**.

## Derrubar

```bash
make down
```

[⬆ Voltar ao topo](#topo)

---

# 🖥 Transferência pela interface

O `make up` já deixa clientes e veículos cadastrados, lidos de
[`fabric/dados_iniciais/`](fabric/dados_iniciais/): 10 clientes com carteira e CNH
(`clientes.csv`), cada um com 100000 XRP na XRPLEVM, e 10 veículos com a CRLV na carteira do proprietário (`veiculos.csv`).
Os clientes `henrique`, `isabela` e `joao` não têm veículo e servem de compradores. Para
cadastrar de novo (ou depois de editar os CSVs): `make cadastro-inicial`.

Em http://localhost:50000:

1. **Transferências → Solicitar transferência**: escolha o veículo, a carteira do
   proprietário como vendedor e outra como comprador (ex.: `RIO2A18`, `ana` → `henrique`). As
   provas das carteiras são verificadas e o pedido aparece em **Listar pedidos** como
   `AGUARDANDO_PAGAMENTO`.
2. **Listar pedidos → Pagar**: a carteira do comprador paga o vendedor na XRPLEVM (o valor do
   pedido é em axrp, 18 casas). Com o ack, o pagamento é registrado e o pedido vai a
   `AGUARDANDO_CRLV`; o Detran revoga a CRLV antiga e emite a nova na carteira do comprador,
   o pedido passa sozinho a `CONCLUIDO` e o veículo muda de dono.

Novos clientes e veículos podem ser criados em **Identidades** (carteira e credenciais) e
**Veículos → Cadastrar veículo**.

[⬆ Voltar ao topo](#topo)

---

# 🔧 Hands-on

Subida parte por parte, uso pelo terminal e testes de cada fluxo:

- [Autenticação (AuthN/Z)](docs/handson/autenticacao/README.md)
- [Pagamento](docs/handson/pagamento/README.md)
- [Execução do contrato](docs/handson/execucao-contrato/README.md)

[⬆ Voltar ao topo](#topo)

---

## 📄 Código-fonte

🔗 [https://github.com/cosmosYUI/detran](https://github.com/cosmosYUI/detran)

[⬆ Voltar ao topo](#topo)
