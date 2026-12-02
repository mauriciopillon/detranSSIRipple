#!/usr/bin/env python3
"""Orquestra a topologia XRPLEVM usada pelo DETRAN."""
import argparse
from dataclasses import replace
import json
import os
from pathlib import Path
import socket
import subprocess
import sys
import urllib.request

RAIZ = Path(__file__).resolve().parents[2]
MODULO = RAIZ / 'src_codes/xrplevm-module'
COMPOSE = RAIZ / 'xrplevm/docker/docker-compose.yml'
SERVICOS = ['xrplevm-a', *(f'xrplevm-a-validador-{i}' for i in range(4))]


def carregar():
    sys.path.insert(0, str(MODULO / 'src'))
    from modules.config import load_project_config, select_chains
    arquivo_env = MODULO / '.env'
    config = load_project_config(MODULO, env_file=arquivo_env if arquivo_env.exists() else MODULO / '.env.example')
    chain, = select_chains(config, ['xrplevm-a'])
    ambiente = os.environ.copy()
    ambiente.setdefault('XRPLEVM_IMAGE', 'xrplevm-local:dev')
    ambiente['XRPLEVM_CHAIN_ID'] = chain.chain_id
    ambiente.setdefault('XRPLEVM_NETWORK', config.network.name)
    for chave, porta in [('RPC', chain.ports.rpc), ('REST', chain.ports.rest),
                         ('GRPC', chain.ports.grpc), ('EVM', chain.ports.evm_rpc),
                         ('WS', chain.ports.evm_ws)]:
        ambiente.setdefault(f'XRPLEVM_{chave}_PORT', str(porta))
    return config, ambiente


def executar(comando, ambiente, *, captura=False):
    return subprocess.run(comando, cwd=RAIZ, env=ambiente, check=True,
                          text=True, capture_output=captura)


def compose(ambiente, *args, captura=False):
    return executar(['docker', 'compose', '-f', str(COMPOSE), *args], ambiente, captura=captura)


def rpc_no(ambiente, servico, metodo):
    saida = compose(ambiente, 'exec', '-T', servico, 'curl', '-fsS',
                    f'http://127.0.0.1:26657/{metodo}', captura=True)
    documento = json.loads(saida.stdout)
    if 'error' in documento:
        raise ValueError(f'RPC CometBFT falhou em {servico}: {metodo}')
    return documento['result']


def verificar(ambiente):
    conjunto = rpc_no(ambiente, 'xrplevm-a', 'validators?per_page=100')
    validadores = conjunto['validators']
    poderes = [int(v['voting_power']) for v in validadores]
    if len(validadores) != 4 or len(set(poderes)) != 1 or poderes[0] <= 0:
        raise ValueError('O consenso nao tem quatro validadores com o mesmo poder de voto.')
    enderecos = {v['address'] for v in validadores}
    ids = set()
    for servico in SERVICOS:
        status = rpc_no(ambiente, servico, 'status')
        if status['node_info']['network'] != ambiente['XRPLEVM_CHAIN_ID']:
            raise ValueError(f'Chain ID divergente em {servico}.')
        if status['sync_info']['catching_up'] or int(status['sync_info']['latest_block_height']) < 1:
            raise ValueError(f'No ainda nao sincronizado: {servico}.')
        ids.add(status['node_info']['id'])
        info = status['validator_info']
        if servico == 'xrplevm-a':
            if int(info['voting_power']) != 0 or info['address'] in enderecos:
                raise ValueError('O observador esta participando da votacao.')
        elif info['address'] not in enderecos or int(info['voting_power']) <= 0:
            raise ValueError(f'No nao registrado no conjunto validador: {servico}.')
    if len(ids) != 5:
        raise ValueError('Nos XRPLEVM com identidades P2P duplicadas.')
    payload = json.dumps({'jsonrpc': '2.0', 'id': 1, 'method': 'eth_chainId', 'params': []}).encode()
    request = urllib.request.Request(f'http://127.0.0.1:{ambiente["XRPLEVM_EVM_PORT"]}',
                                     data=payload, headers={'Content-Type': 'application/json'})
    with urllib.request.urlopen(request, timeout=5) as resposta:
        evm = json.load(resposta)
    esperado = int(ambiente['XRPLEVM_CHAIN_ID'].split('_')[1].split('-')[0])
    if int(evm.get('result', '0x0'), 16) != esperado:
        raise ValueError('Chain ID EVM divergente no observador.')
    with urllib.request.urlopen(f'http://127.0.0.1:{ambiente["XRPLEVM_REST_PORT"]}/cosmos/base/tendermint/v1beta1/node_info', timeout=5) as resposta:
        if json.load(resposta)['default_node_info']['network'] != ambiente['XRPLEVM_CHAIN_ID']:
            raise ValueError('REST do observador aponta para outra chain.')
    with socket.create_connection(('127.0.0.1', int(ambiente['XRPLEVM_GRPC_PORT'])), timeout=5):
        pass
    print('XRPLEVM pronta: 4 validadores de mesmo peso + 1 observador sem voto.', flush=True)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('acao', choices=['up', 'down', 'check'])
    parser.add_argument('--timeout', type=int, default=240)
    args = parser.parse_args()
    config, ambiente = carregar()
    if args.acao == 'down':
        compose(ambiente, 'down', '--volumes', '--remove-orphans')
        # Compatibilidade com o antigo make up, limitado a xrplevm-a.
        if ambiente.get('COMPOSE_PROJECT_NAME', 'detran-xrplevm') != 'detran-xrplevm':
            return
        antigos = executar(['docker', 'ps', '--all', '--filter', 'label=com.docker.compose.project=docker',
                            '--filter', 'label=com.docker.compose.service=xrplevm-a', '--quiet'],
                           ambiente, captura=True).stdout.split()
        for container in antigos:
            volume = executar(['docker', 'inspect', '--format',
                               '{{range .Mounts}}{{if eq .Destination "/app/.exrpd"}}{{.Name}}{{end}}{{end}}', container],
                              ambiente, captura=True).stdout.strip()
            executar(['docker', 'rm', '--force', container], ambiente)
            if volume:
                executar(['docker', 'volume', 'rm', volume], ambiente)
        return
    if args.acao == 'check':
        verificar(ambiente)
        return
    from modules.lifecycle import ensure_network, verify_docker
    verify_docker(RAIZ)
    antigos = executar(['docker', 'ps', '--filter', 'label=com.docker.compose.project=docker',
                        '--filter', 'label=com.docker.compose.service=xrplevm-a', '--quiet'],
                       ambiente, captura=True)
    if antigos.stdout.strip():
        raise ValueError('A xrplevm-a antiga ainda esta ativa. Pare o ambiente anterior antes de iniciar a nova topologia; seus volumes nao foram alterados.')
    ensure_network(RAIZ, replace(config.network, name=ambiente['XRPLEVM_NETWORK']))
    imagem = subprocess.run(['docker', 'image', 'inspect', ambiente['XRPLEVM_IMAGE']],
                            env=ambiente, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    if imagem.returncode:
        compose(ambiente, 'build', 'xrplevm-init')
    compose(ambiente, 'up', '--detach', '--wait', '--wait-timeout', str(args.timeout))
    verificar(ambiente)


if __name__ == '__main__':
    try:
        main()
    except (OSError, ValueError, RuntimeError, subprocess.CalledProcessError) as erro:
        print(f'Falha na rede XRPLEVM: {erro}', file=sys.stderr)
        sys.exit(1)
