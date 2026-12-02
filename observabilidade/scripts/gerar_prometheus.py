#!/usr/bin/env python3
"""
Gera o .runtime/prometheus.yml da observabilidade a partir da configuracao de
cada rede, para os alvos acompanharem as portas:
  Fabric     operations_port dos orderers e peers (fabric/project_config/detran_BFT.yaml)
  indy_besu  portas.metricas + indice do validador (indy-besu/config/rede.yaml)
  XRPLEVM    XRPLEVM_METRICAS_PORT e XRPLEVM_V<i>_METRICAS_PORT (padrao 26660..26664)
  Pushgateway e recursos (CPU e memoria por container) pelas variaveis do compose.
Os alvos da indy_besu ficam em HOST_INDY e os da XRPLEVM em HOST_XRPLEVM (padrao
127.0.0.1; na baia, o IP de cada maquina); Fabric, Pushgateway e o proprio
Prometheus nesta maquina. O recursos roda em cada maquina distinta.

Uso: python3 gerar_prometheus.py [saida]
"""

import os
import sys
from pathlib import Path

import yaml

OBS = Path(__file__).resolve().parent.parent
PROJETO = OBS.parent
SAIDA = OBS / ".runtime" / "prometheus.yml"


def porta_env(nome, padrao):
    return int(os.environ.get(nome) or padrao)


LOCAL = "127.0.0.1"


def host_env(nome):
    return os.environ.get(nome) or LOCAL


def alvo(porta, host=LOCAL, **rotulos):
    return {"targets": [f"{host}:{porta}"], "labels": {"maquina": host, **rotulos}}


def alvos_fabric():
    topo = yaml.safe_load((PROJETO / "fabric/project_config/detran_BFT.yaml").read_text())
    alvos = [alvo(n["operations_port"], rede="fabric", no=n["name"], papel="orderer")
             for n in topo["orderer"]["nodes"] if n.get("operations_port")]
    for org in topo["organizations"]:
        alvos += [alvo(p["operations_port"], rede="fabric", no=f"{p['name']}.{org['name']}", papel="peer")
                  for p in org["peers"] if p.get("operations_port")]
    return alvos


def alvos_indy():
    cfg = yaml.safe_load((PROJETO / "indy-besu/config/rede.yaml").read_text())
    base = cfg["portas"].get("metricas")
    if not base:
        return []
    nome = cfg["rede"]["nome"]
    host = host_env("HOST_INDY")
    return [alvo(int(base) + i, host, rede="indy_besu", no=nome if i == 0 else f"{nome}_{i}", papel="validador")
            for i in range(int(cfg["rede"]["validadores"]))]


def alvos_xrplevm():
    host = host_env("HOST_XRPLEVM")
    alvos = [alvo(porta_env("XRPLEVM_METRICAS_PORT", 26660), host, rede="xrplevm", no="xrplevm-a", papel="observador")]
    alvos += [alvo(porta_env(f"XRPLEVM_V{i}_METRICAS_PORT", 26661 + i), host, rede="xrplevm",
                   no=f"xrplevm-a-validador-{i}", papel="validador") for i in range(4)]
    return alvos


def gerar():
    intervalo = os.environ.get("PROMETHEUS_INTERVALO", "5s")
    trabalhos = [
        {"job_name": "prometheus", "static_configs": [alvo(porta_env("PROMETHEUS_PORT", 9190))]},
        # metricas do Caliper: os rotulos de cenario e rodada vem de quem envia;
        # a cada 2 s para o TPS na janela de 10 s (Q20)
        {"job_name": "pushgateway", "honor_labels": True, "scrape_interval": "2s",
         "static_configs": [alvo(porta_env("PUSHGATEWAY_PORT", 9191))]},
        # um recursos por maquina (a mesma, nesta maquina so)
        {"job_name": "recursos", "static_configs": [
            alvo(porta_env("RECURSOS_PORT", 8180), h)
            for h in dict.fromkeys([LOCAL, host_env("HOST_INDY"), host_env("HOST_XRPLEVM")])]},
        {"job_name": "fabric", "static_configs": alvos_fabric()},
        {"job_name": "indy_besu", "static_configs": alvos_indy()},
        {"job_name": "xrplevm", "static_configs": alvos_xrplevm()},
    ]
    return {"global": {"scrape_interval": intervalo, "evaluation_interval": intervalo},
            "scrape_configs": [t for t in trabalhos if t["static_configs"]]}


def main():
    saida = Path(sys.argv[1]) if len(sys.argv) > 1 else SAIDA
    saida.parent.mkdir(parents=True, exist_ok=True)
    cfg = gerar()
    cabecalho = "# Gerado por observabilidade/scripts/gerar_prometheus.py. Nao editar.\n"
    saida.write_text(cabecalho + yaml.safe_dump(cfg, sort_keys=False, allow_unicode=True))
    saida.chmod(0o644)
    total = sum(len(c["targets"]) for t in cfg["scrape_configs"] for c in t["static_configs"])
    print(f"{saida.name}: {total} alvos em {len(cfg['scrape_configs'])} jobs")


if __name__ == "__main__":
    main()
