// Executado sob run.lock, antes de iniciar a rodada e suas medicoes.
const fs = require('fs');
const path = require('path');
const { lerParametros } = require('../src/lib/parametros');
const { lerContas, marcador } = require('../src/lib/contas');
const { abrirFabric } = require('../src/lib/fabric');
const { rpcEthereum } = require('../../comum/src/lib/rpc');
const { recuperarConta, recuperarReserva } = require('../src/lib/recuperacao');
const { pastaFila } = require('../../comum/src/lib/fila-fabric');

async function recuperarContas(workspace, opcoes = {}) {
  const { configs: config } = lerParametros(path.join(workspace, '.runtime'));
  const pool = lerContas(path.join(workspace, '.runtime', 'payment-accounts.json'));
  const contas = pool.senders.slice(0, config.workers);
  const fila = process.env.FABRIC_CHANNEL ? pastaFila(workspace, process.env.FABRIC_CHANNEL) : null;
  if (!(fila && fs.existsSync(fila)) &&
      !contas.some((conta) => fs.existsSync(marcador(workspace, conta.address)))) return [];
  const fabric = opcoes.fabric || abrirFabric(JSON.parse(fs.readFileSync(
    path.join(workspace, '.runtime', 'fabric.json'), 'utf8')), config.rpcTimeoutMs);
  const rpc = opcoes.rpc || rpcEthereum(config);
  const resultados = [];
  try {
    if (fila && fs.existsSync(fila)) {
      const arquivo = path.join(fila, 'owner.json');
      const dono = JSON.parse(fs.readFileSync(arquivo, 'utf8'));
      const conta = pool.senders.find((item) => item.address.toLowerCase() === dono.sender?.toLowerCase());
      if (!conta) throw new Error('Proprietario do envio Fabric nao encontrado no pool.');
      const recuperado = await recuperarReserva(arquivo, conta, config, {
        consultar: (id, prazo) => fabric.consultar(id, prazo), rpc,
      });
      if (recuperado.estado !== 'liberada') throw new Error('Envio Fabric anterior permanece indeterminado.');
      fs.rmdirSync(fila);
      console.log('Recuperacao: bloqueio do envio Fabric anterior liberado apos confirmar a execucao.');
    }
    for (const [worker, conta] of contas.entries()) {
      const resultado = await recuperarConta(workspace, conta, config, {
        consultar: (id, prazo) => fabric.consultar(id, prazo), rpc,
      });
      resultados.push({ worker, ...resultado });
      if (resultado.estado !== 'livre') {
        console.log(`Recuperacao: worker ${worker}, conta ${resultado.estado} (${resultado.motivo}).`);
      }
    }
  } finally {
    fabric.fechar();
  }
  if (resultados.some((r) => r.estado === 'bloqueada')) {
    throw new Error('Recuperacao incompleta: reservas preservadas; confira os pagamentos antes de repetir.');
  }
  return resultados;
}

if (require.main === module) {
  recuperarContas(path.resolve(__dirname, '..')).catch(() => {
    console.error('Nao foi possivel liberar todas as contas da rodada. Marcadores indeterminados foram preservados.');
    process.exitCode = 1;
  });
}

module.exports = { recuperarContas };
