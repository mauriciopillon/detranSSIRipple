#!/usr/bin/env python3
"""Executa o benchmark e amostra docker stats no host, sem montar o socket."""
import datetime
import json
import math
import os
from pathlib import Path
import re
import subprocess
import sys
import threading
import time
import uuid
from zoneinfo import ZoneInfo


def memoria_bytes(texto):
    numero, unidade = re.fullmatch(r"([0-9.]+)\s*([A-Za-z]+)", texto.strip()).groups()
    unidades = {"B": 1, "kB": 1000, "MB": 1000**2, "GB": 1000**3,
                "TB": 1000**4, "KiB": 1024, "MiB": 1024**2,
                "GiB": 1024**3, "TiB": 1024**4}
    return round(float(numero) * unidades[unidade])


def validar_config(config):
    if not isinstance(config, dict) or any(not isinstance(config.get(campo), bool) for campo in ["cpu", "memory"]):
        raise ValueError("metrics.resources.cpu e memory devem ser booleanos")
    intervalo = config.get("intervalSeconds")
    if (isinstance(intervalo, bool) or not isinstance(intervalo, (int, float))
            or not math.isfinite(intervalo) or intervalo < 1):
        raise ValueError("resources.intervalSeconds deve ser pelo menos 1")
    nomes = config.get("containers")
    if not isinstance(nomes, list) or any(
            not isinstance(nome, str) or not re.fullmatch(r"[a-zA-Z0-9][a-zA-Z0-9_.-]*", nome)
            for nome in nomes):
        raise ValueError("resources.containers deve ser uma lista de nomes/IDs Docker")


def coletar(config, parar, pasta, run, resumo):
    comando = ["docker", "stats", "--no-stream", "--format", "{{json .}}", *config["containers"]]
    with (pasta / f"pagamento-{run}-recursos.jsonl").open("x") as arquivo:
        while not parar.is_set():
            inicio = time.monotonic()
            try:
                saida = subprocess.run(comando, capture_output=True, text=True, timeout=15, check=True)
                timestamp = datetime.datetime.now(datetime.timezone.utc).isoformat()
                for linha in saida.stdout.splitlines():
                    dado = json.loads(linha)
                    registro = {"timestamp": timestamp, "container": dado["Name"], "container_id": dado["ID"]}
                    valores = {}
                    if config["cpu"]:
                        valores["cpu_percent"] = float(dado["CPUPerc"].rstrip("%"))
                    if config["memory"]:
                        memoria, limite = map(memoria_bytes, dado["MemUsage"].split("/"))
                        valores["memory_bytes"] = memoria
                        registro.update(memory_limit_bytes=limite, memory_percent=float(dado["MemPerc"].rstrip("%")))
                    if not all(map(math.isfinite, [*valores.values(), registro.get("memory_percent", 0)])):
                        raise ValueError("Estatistica Docker invalida")
                    registro.update(valores)
                    arquivo.write(json.dumps(registro) + "\n")
                    chave = f'{dado["Name"]}/{dado["ID"]}'
                    item = resumo["containers"].setdefault(chave, {"amostras": 0})
                    item["amostras"] += 1
                    for campo, valor in valores.items():
                        item[campo + "_soma"] = item.get(campo + "_soma", 0) + valor
                        item[campo + "_max"] = max(item.get(campo + "_max", 0), valor)
                arquivo.flush()
            except (subprocess.SubprocessError, OSError, ValueError, KeyError, AttributeError):
                # Nao registra saidas de comandos nem dados de outros processos.
                resumo["erros_coleta"] += 1
            parar.wait(max(0, config["intervalSeconds"] - (time.monotonic() - inicio)))


def executar(workspace, comando):
    config = json.loads((workspace / "test-params.json").read_text())["metrics"]["resources"]
    validar_config(config)
    ambiente = os.environ.copy()
    run = str(uuid.uuid4())
    ambiente["CALIPER_RUN_ID"] = run
    nome = datetime.datetime.now(ZoneInfo("America/Sao_Paulo")).strftime("%Y-%m-%d_%H-%M-%S-%f")
    pasta = workspace / "results" / nome
    pasta.mkdir(parents=True, exist_ok=False)
    ambiente["CALIPER_RESULTS_SUBDIR"] = nome
    print(f"Resultados: {pasta}", flush=True)
    # Smoke e consultas usam a mesma organizacao, sem coleta de recursos.
    if ambiente.get("CALIPER_CENARIO", "pagamento") != "pagamento":
        config = {**config, "cpu": False, "memory": False}
    if not (config["cpu"] or config["memory"]):
        return subprocess.call(comando, env=ambiente)
    resumo = {"run": run, "interval_seconds": config["intervalSeconds"],
              "selecao": config["containers"], "inicio": time.time(),
              "erros_coleta": 0, "containers": {}}
    parar = threading.Event()
    thread = threading.Thread(target=coletar, args=(config, parar, pasta, run, resumo))
    thread.start()
    try:
        return subprocess.call(comando, env=ambiente)
    finally:
        parar.set()
        thread.join()
        resumo["fim"] = time.time()
        for item in resumo["containers"].values():
            for campo in ["cpu_percent", "memory_bytes"]:
                if campo + "_soma" in item:
                    item[campo + "_media"] = item.pop(campo + "_soma") / item["amostras"]
        resumo["status"] = ("sem_amostras" if not resumo["containers"] else
                            "parcial" if resumo["erros_coleta"] else "ok")
        (pasta / f"pagamento-{run}-recursos-summary.json").write_text(json.dumps(resumo, indent=2) + "\n")
        print(f'Recursos: {resumo["status"]}; {len(resumo["containers"])} container(s).', file=sys.stderr)


if __name__ == "__main__":
    sys.exit(executar(Path(__file__).resolve().parent.parent, sys.argv[1:]))
