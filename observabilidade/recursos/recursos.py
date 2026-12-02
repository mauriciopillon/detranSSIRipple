#!/usr/bin/env python3
"""
Exporter de CPU e memoria por container para o Prometheus, no lugar do
cAdvisor: com o image store do containerd (Docker 29) o cAdvisor nao identifica
os containers. Le o cgroup v2 de cada container (cpu.stat, memory.current,
memory.stat) e o nome e os rotulos compose pela API do Docker, a cada scrape.
Mesmos nomes de metrica do cAdvisor:
  container_cpu_usage_seconds_total     contador (use rate())
  container_memory_usage_bytes          memory.current
  container_memory_working_set_bytes    memory.current - inactive_file
  machine_cpu_cores                     CPUs da maquina
Rotulos: name, container_label_com_docker_compose_project e _service.

Variaveis: RECURSOS_ENDERECO (127.0.0.1), RECURSOS_PORTA (8180),
DOCKER_SOCK (/var/run/docker.sock), CGROUP_RAIZ (/sys/fs/cgroup).
So leitura: nao altera containers nem o Docker.
"""

import http.client
import json
import os
import socket
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

ENDERECO = os.environ.get("RECURSOS_ENDERECO", "127.0.0.1")
PORTA = int(os.environ.get("RECURSOS_PORTA", "8180"))
DOCKER_SOCK = os.environ.get("DOCKER_SOCK", "/var/run/docker.sock")
CGROUP = Path(os.environ.get("CGROUP_RAIZ", "/sys/fs/cgroup"))

METRICAS = [
    ("container_cpu_usage_seconds_total", "counter", "Tempo de CPU acumulado do container (s)."),
    ("container_memory_usage_bytes", "gauge", "Memoria do cgroup do container (memory.current)."),
    ("container_memory_working_set_bytes", "gauge", "Memoria em uso sem o cache inativo de arquivos."),
]


class DockerSocket(http.client.HTTPConnection):
    def __init__(self):
        super().__init__("docker", timeout=5)

    def connect(self):
        self.sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        self.sock.settimeout(5)
        self.sock.connect(DOCKER_SOCK)


def containers():
    conexao = DockerSocket()
    try:
        conexao.request("GET", "/containers/json")
        resposta = conexao.getresponse()
        if resposta.status != 200:
            raise RuntimeError(f"API do Docker respondeu {resposta.status}")
        return json.loads(resposta.read())
    finally:
        conexao.close()


# cgroup do container: driver systemd (system.slice/docker-<id>.scope) ou cgroupfs (docker/<id>)
def pasta_cgroup(cid):
    for pasta in (CGROUP / "system.slice" / f"docker-{cid}.scope", CGROUP / "docker" / cid):
        if pasta.is_dir():
            return pasta
    return None


def ler_chaves(arquivo):
    valores = {}
    for linha in arquivo.read_text().splitlines():
        chave, _, valor = linha.partition(" ")
        if valor.isdigit():
            valores[chave] = int(valor)
    return valores


def medir(pasta):
    cpu = ler_chaves(pasta / "cpu.stat").get("usage_usec", 0) / 1e6
    uso = int((pasta / "memory.current").read_text())
    inativo = ler_chaves(pasta / "memory.stat").get("inactive_file", 0)
    return cpu, uso, max(uso - inativo, 0)


def rotulos(container):
    labels = container.get("Labels") or {}
    pares = {
        "name": (container.get("Names") or ["/"])[0].lstrip("/"),
        "container_label_com_docker_compose_project": labels.get("com.docker.compose.project", ""),
        "container_label_com_docker_compose_service": labels.get("com.docker.compose.service", ""),
    }
    escapar = lambda v: v.replace("\\", "\\\\").replace('"', '\\"').replace("\n", "\\n")
    return ",".join(f'{k}="{escapar(v)}"' for k, v in pares.items())


def exposicao():
    linhas = {nome: [f"# HELP {nome} {ajuda}", f"# TYPE {nome} {tipo}"] for nome, tipo, ajuda in METRICAS}
    for container in containers():
        pasta = pasta_cgroup(container["Id"])
        if pasta is None:
            continue
        try:
            valores = medir(pasta)
        except (OSError, ValueError):
            continue  # container parou entre a listagem e a leitura
        r = rotulos(container)
        for (nome, _, _), valor in zip(METRICAS, valores):
            linhas[nome].append(f"{nome}{{{r}}} {valor}")
    saida = [linha for grupo in linhas.values() for linha in grupo]
    saida += ["# HELP machine_cpu_cores CPUs da maquina.", "# TYPE machine_cpu_cores gauge",
              f"machine_cpu_cores {os.cpu_count()}"]
    return "\n".join(saida) + "\n"


class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path == "/healthz":
            return self.responder(200, "ok\n")
        if self.path != "/metrics":
            return self.responder(404, "nao encontrado\n")
        try:
            self.responder(200, exposicao(), "text/plain; version=0.0.4")
        except Exception as erro:  # noqa: BLE001 - o scrape falha, o exporter segue
            self.responder(503, f"falha na coleta: {erro}\n")

    def responder(self, status, corpo, tipo="text/plain"):
        dados = corpo.encode()
        self.send_response(status)
        self.send_header("Content-Type", tipo)
        self.send_header("Content-Length", str(len(dados)))
        self.end_headers()
        self.wfile.write(dados)

    def log_message(self, *_):
        pass


if __name__ == "__main__":
    print(f"recursos: metricas em http://{ENDERECO}:{PORTA}/metrics", flush=True)
    ThreadingHTTPServer((ENDERECO, PORTA), Handler).serve_forever()
