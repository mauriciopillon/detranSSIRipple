// Exclusao mutua entre processos: uma proposta/commit por canal de cada vez.
const fs = require('fs');
const path = require('path');
const { randomUUID } = require('crypto');
const { performance } = require('perf_hooks');
const { setTimeout: esperar } = require('node:timers/promises');

function pastaFila(workspace, canal) {
  if (!/^channel-\d+$/.test(canal)) throw new Error('Canal da fila invalido.');
  return path.join(workspace, '.runtime', `fabric-send-${canal}.lock`);
}

async function adquirirEnvio(workspace, registro, timeoutMs) {
  const pasta = pastaFila(workspace, registro.canal);
  const arquivo = path.join(pasta, 'owner.json');
  const inicio = performance.now();
  const dono = { ...registro, lockToken: randomUUID(), estado_envio: 'em_andamento' };
  while (true) {
    try {
      fs.mkdirSync(pasta);
    } catch (erro) {
      if (erro.code !== 'EEXIST') throw erro;
      // Nunca expira o bloqueio de outro envio por tempo decorrido.
      try {
        const atual = JSON.parse(fs.readFileSync(arquivo, 'utf8'));
        if (atual.estado_envio === 'indeterminado' || atual.run !== registro.run) {
          throw new Error('Envio Fabric anterior exige recuperacao.');
        }
      } catch (leitura) {
        // ENOENT ou JSON incompleto: o dono acabou de criar a pasta e ainda grava owner.json.
        if (leitura.code !== 'ENOENT' && !(leitura instanceof SyntaxError)) throw leitura;
      }
      if (performance.now() - inicio >= timeoutMs) throw new Error('Prazo de espera da fila Fabric excedido.');
      await esperar(25);
      continue;
    }
    // Uma queda antes de gravar owner.json preserva o diretorio para inspecao.
    fs.writeFileSync(arquivo, JSON.stringify(dono), { flag: 'wx', mode: 0o600 });
    function conferir() {
      const atual = JSON.parse(fs.readFileSync(arquivo, 'utf8'));
      if (atual.lockToken !== dono.lockToken) throw new Error('Proprietario da fila Fabric divergente.');
    }
    return {
      liberar() {
        conferir();
        fs.unlinkSync(arquivo);
        fs.rmdirSync(pasta);
      },
      bloquear() {
        conferir();
        fs.writeFileSync(arquivo, JSON.stringify({ ...dono, estado_envio: 'indeterminado' }), { mode: 0o600 });
      },
    };
  }
}

module.exports = { adquirirEnvio, pastaFila };
