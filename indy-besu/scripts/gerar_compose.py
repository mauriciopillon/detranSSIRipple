#!/usr/bin/env python3
"""
Gera o docker-compose.nos.yml da indy_besu a partir do config/rede.yaml:
um servico de init (genesis, chaves e static-nodes num volume) e N
validadores QBFT. O no 0 fica nas portas do host. Os containers se chamam
detran_indy_besu_validador_1..N (servicos do compose: indy_besu, indy_besu_1, ...).

Uso: python3 gerar_compose.py [rede.yaml] [saida.yml]
"""

import sys
from pathlib import Path

import yaml

BASE = Path(__file__).resolve().parent.parent
ENTRADA = BASE / "config" / "rede.yaml"
SAIDA = BASE / "docker" / "docker-compose.nos.yml"

IMAGEM = "detran-indy-besu:local"
BUILD = {"context": "..", "dockerfile": "docker/Dockerfile", "target": "besu"}
REDE_DIR = "/opt/besu/rede"

# BFT: n >= 3f+1
MINIMO_BFT = 4


def nome_no(nome_rede, i):
    return nome_rede if i == 0 else f"{nome_rede}_{i}"


# nome do container do no i (numerado a partir de 1)
def container_no(i):
    return f"detran_indy_besu_validador_{i + 1}"


# host do no no enode: o besu nao aceita "_" em hostname
def host_no(i):
    return f"validador-{i}"


def gerar(cfg):
    rede = cfg["rede"]
    portas = cfg["portas"]
    relayer = cfg["relayer"]
    n = int(rede["validadores"])
    nome = rede["nome"]

    if n < 1:
        sys.exit("rede.validadores precisa ser >= 1")
    if n < MINIMO_BFT:
        f = (n - 1) // 3
        print(f"[AVISO] {n} validador(es): tolera {f} falha(s); BFT pede >= {MINIMO_BFT}",
              file=sys.stderr)

    nos = [nome_no(nome, i) for i in range(n)]

    servicos = {
        f"{nome}_init": {
            "image": IMAGEM,
            "container_name": "detran_indy_besu_init",
            "build": dict(BUILD),
            "command": ["init"],
            "environment": {
                "NETWORK_NAME": nome,
                "CHAIN_ID": str(rede["chain_id"]),
                "BLOCK_PERIOD_SECONDS": str(rede["block_period"]),
                "REQUEST_TIMEOUT_SECONDS": str(rede["request_timeout"]),
                "EPOCH_LENGTH": str(rede["epoch"]),
                # hosts dos validadores, na ordem das chaves
                "VALIDADORES_HOSTS": " ".join(host_no(i) for i in range(n)),
                "RELAYER_ADDRESS": relayer["endereco"],
                "RELAYER_PRIVATE_KEY": relayer["chave_privada"],
                "INDY_CONTRACTS_GENESIS": "/opt/besu/indy/ContractsGenesis.json",
            },
            "volumes": [
                f"rede:{REDE_DIR}",
                "../../src_codes/indy-besu/smart_contracts/ContractsGenesis.json"
                ":/opt/besu/indy/ContractsGenesis.json:ro",
            ],
        }
    }

    for i, no in enumerate(nos):
        servico = {
            "image": IMAGEM,
            "build": dict(BUILD),
            "container_name": container_no(i),
            "command": ["no"],
            "environment": {"NETWORK_NAME": nome, "NO_INDICE": str(i)},
            "volumes": [f"rede:{REDE_DIR}:ro"],
            "networks": {"default": {"aliases": [host_no(i)]}},
            "depends_on": {f"{nome}_init": {"condition": "service_completed_successfully"}},
            # saudavel quando o no ja tem bloco (consenso andando)
            "healthcheck": {
                "test": ["CMD-SHELL",
                         "[ \"$(cast block-number --rpc-url http://127.0.0.1:8545 2>/dev/null"
                         " || echo 0)\" -gt 0 ]"],
                "interval": "1s",
                "timeout": "2s",
                "retries": 120,
            },
        }
        servico["ports"] = []
        if i == 0:
            servico["ports"] = [
                f"{portas['rpc_http']}:8545",
                f"{portas['rpc_ws']}:8546",
                f"{portas['p2p']}:30303",
            ]
        # metricas Prometheus de cada validador: 127.0.0.1, ou 0.0.0.0 na baia (EXPOR_BIND)
        if portas.get("metricas"):
            servico["ports"].append(f"${{EXPOR_BIND:-127.0.0.1}}:{int(portas['metricas']) + i}:9545")
        if not servico["ports"]:
            del servico["ports"]
        servicos[no] = servico

    return {"services": servicos, "volumes": {"rede": {}}}


def main():
    entrada = Path(sys.argv[1]) if len(sys.argv) > 1 else ENTRADA
    saida = Path(sys.argv[2]) if len(sys.argv) > 2 else SAIDA
    cfg = yaml.safe_load(entrada.read_text())
    compose = gerar(cfg)
    cabecalho = f"# Gerado por scripts/gerar_compose.py a partir de {entrada.name}. Nao editar.\n"
    saida.write_text(cabecalho + yaml.safe_dump(compose, sort_keys=False, allow_unicode=True))
    print(f"{saida.name}: {cfg['rede']['validadores']} validador(es)")


if __name__ == "__main__":
    main()
