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
- [🧪 Exemplos de Uso](#-exemplos-de-uso)
- [📄 Código-fonte](#-código-fonte)

---

# 📁 Estrutura do Projeto

```text
IC_Detran/
├── fabric/                    # Orquestrador Python + rede DetranNetwork
│   ├── main.py / src/         # Sobe/derruba a rede a partir de YAML
│   ├── project_config/        # detran_BFT.yaml
│   ├── chaincode/
│   │   ├── cc_veiculo/        # Registro de veículos e reserva
│   │   ├── cc_transferencia/  # Pedido de transferência e verificação das provas
│   │   ├── cc_ibc/            # Módulo IBC do Fabric (pagamento)
│   │   └── processo/          # Tipos e funções comuns aos chaincodes
│   ├── identidades/           # svc-detran, invocar.sh, configurar_processo.sh
│   ├── cmd/gen-fabric-config/ # Artefatos do Fabric para o relayer
│   └── scripts/               # Scripts .sh da rede (set_env, ledger_cli, ...)
├── indy-besu/                 # Docker do nó Besu com os contratos Indy
├── credenciais/               # Serviço AnonCreds em Rust (indy-credx + indy-besu-vdr)
│   ├── src/bin/               # servico, detran, carteira, did
│   ├── scripts/test/          # teste_servico.sh, teste_emissao.sh
│   └── dados/                 # Artefatos do Detran e carteiras de teste (runtime)
├── frontend/                  # UI web (:50000)
├── contratos/                 # fabric-msp-client e scripts de deploy na Indy-Besu
├── relayer/                   # yui-relayer (yrly) com as chains Fabric e Indy-Besu
│   ├── configs/path/          # Paths Fabric ⇄ Indy (e o mock em test/)
│   ├── docker/                # Relayer em container
│   └── scripts/fabric_indy/   # Handshake, channel e testes (test/)
├── src_codes/                 # Submódulos de terceiros (ver abaixo)
├── docs/diagrams/             # Diagramas (AuthN-Z e pagamento)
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
- Node.js 20 (para os contratos do `yui-ibc-solidity`; o front roda em container)
- `jq` e Foundry (`cast`, usado na auditoria do `fluxo-front`)

### Clonar

```bash
git clone --recurse-submodules https://github.com/cosmosYUI/detran
```

[⬆ Voltar ao topo](#topo)

---

# ▶ Como Executar

Antes de subir, confira com `docker ps` que nenhum ambiente anterior está no ar.

## Subir tudo

```bash
make up-indy up-fabric configurar-processo up-servico up-front
```

| Alvo | O que faz |
|---|---|
| `up-indy` | Sobe o nó Indy-Besu (gera os contratos do genesis na primeira vez) |
| `up-fabric` | Sobe a DetranNetwork e registra a identidade `svc-detran` |
| `configurar-processo` | Publica os artefatos do Detran na Indy-Besu e grava a config do `cc_transferencia` (DID do Detran, taxa, prazo e URL do serviço pelo gateway da rede do Fabric) |
| `up-servico` | Sobe o serviço de credenciais em `0.0.0.0:8080` |
| `up-front` | Sobe a interface em http://localhost:50000 |

## Derrubar

```bash
make down-front down-fabric down-indy down-servico
```

## Base IBC (opcional)

Só é necessária para o teste de mensagens IBC entre Fabric e Indy-Besu:

```bash
make indy-deploy-ibc indy-deploy-fabric-msp handshake-fabric-indy channel-mock
make teste-mensagens
```

[⬆ Voltar ao topo](#topo)

---

# 🧪 Exemplos de Uso

## 1. Transferência pela interface

Em http://localhost:50000:

1. **Identidades** → crie as carteiras do vendedor e do comprador.
2. Emita CNH para as duas e a CRLV da placa para o vendedor.
3. **Veículos** → cadastre o veículo com o DID do vendedor e o id da CRLV.
4. **Transferências** → escolha o veículo e as carteiras e solicite. O pedido aparece em *Listar pedidos* como `AGUARDANDO_PAGAMENTO`.

## 2. Consultas pela CLI

```bash
./fabric/identidades/invocar.sh svc-detran cc_veiculo \
'{"function":"GetVeiculo","Args":["ABC1D23"]}' query | jq .

./fabric/identidades/invocar.sh svc-detran cc_transferencia \
'{"function":"ListarPedidos","Args":[]}' query | jq .

./fabric/identidades/invocar.sh svc-detran cc_transferencia \
'{"function":"ConsultarConfig","Args":[]}' query | jq .
```

## 3. Credenciais pela CLI

```bash
make carteira-nova NOME=ana
make detran-emitir TIPO=CNH CARTEIRA=ana ATRIBUTOS="categoria=B validade=20310101"
make detran-emitidas
make detran-revogar TIPO=CNH INDICE=1
```

> As carteiras de teste ficam em `credenciais/dados/carteiras/`. 

[⬆ Voltar ao topo](#topo)

---

## 📄 Código-fonte

🔗 [https://github.com/cosmosYUI/detran](https://github.com/cosmosYUI/detran)

[⬆ Voltar ao topo](#topo)
