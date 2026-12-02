// Gera a configuracao Caliper e congela os parametros usados pelos workers.
const fs = require('fs');
const path = require('path');
const { getAddress } = require('ethers');
const { lerParametros } = require('../src/lib/parametros');
const { lerContas } = require('../src/lib/contas');
const { monitoresTransacao } = require('../../comum/src/lib/monitores');

function prepararBenchmark(workspace) {
  const parametros = lerParametros(workspace);
  const config = parametros.configs;
  const pool = lerContas(path.join(workspace, '.runtime', 'payment-accounts.json'));
  if (pool.senders.length < config.accounts ||
      (config.receiver && pool.receiver !== getAddress(config.receiver))) {
    throw new Error('Pool existente difere de test-params.json; confira a preparacao das contas.');
  }
  const benchmark = {
    test: {
      name: 'detran-pagamento-ate-ack',
      description: 'VP -> cc_ibc -> XRPLEVM -> ACK no Fabric, sem pedido ou veiculo',
      workers: { number: config.workers },
      rounds: [{
        label: 'pagamento-ate-ack',
        txNumber: config.txNumber,
        rateControl: { type: '../comum/src/rate-controllers/sequencial.js' },
        workload: { module: 'src/workloads/pagamento.js' },
      }],
    },
    ...monitoresTransacao(workspace),
  };
  for (const [nome, conteudo] of [['test-params.json', parametros], ['pagamento.json', benchmark]]) {
    fs.writeFileSync(path.join(workspace, '.runtime', nome), `${JSON.stringify(conteudo, null, 2)}\n`, { mode: 0o600 });
  }
}

if (require.main === module) {
  try {
    prepararBenchmark(path.resolve(__dirname, '..'));
  } catch (erro) {
    console.error(`Nao foi possivel preparar benchmark: ${erro.message}`);
    process.exitCode = 1;
  }
}

module.exports = { prepararBenchmark };
