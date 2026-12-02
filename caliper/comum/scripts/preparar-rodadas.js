// Congela os parametros e gera uma rodada por taxa (fixed-rate), em ordem
// crescente, no workspace atual:
//   node preparar-rodadas.js <estado dos pares> <descricao> [campos exigidos em configs...]
// Exige um par no estado pedido por transacao.
const fs = require('fs');
const path = require('path');
const { lerParametros, totalTransacoes } = require('../src/lib/parametros');
const { consolidar } = require('../src/lib/pares');
const { monitoresTransacao } = require('../src/lib/monitores');

const workspace = process.cwd();
const cenario = path.basename(workspace);
const [alvo, descricao, ...exigidos] = process.argv.slice(2);
try {
  if (!alvo || !descricao) throw new Error('Informe o estado dos pares e a descricao.');
  const parametros = lerParametros(workspace, exigidos);
  const config = parametros.configs;
  const disponiveis = consolidar(workspace, alvo);
  if (disponiveis < totalTransacoes(config)) {
    throw new Error(`${disponiveis} pares ${alvo} para ${totalTransacoes(config)} transacoes; rode make up caliper-${cenario}.`);
  }
  const benchmark = {
    test: {
      name: `detran-${cenario}`,
      description: descricao,
      workers: { number: config.workers },
      rounds: config.rodadas.map((rodada) => ({
        label: `${cenario}-${rodada.tps}tps`,
        txNumber: rodada.tx,
        rateControl: { type: 'fixed-rate', opts: { tps: rodada.tps } },
        workload: { module: '../comum/src/workloads/operacao.js' },
      })),
    },
    ...monitoresTransacao(workspace),
  };
  for (const [nome, conteudo] of [['test-params.json', parametros], [`${cenario}.json`, benchmark]]) {
    fs.writeFileSync(path.join(workspace, '.runtime', nome), `${JSON.stringify(conteudo, null, 2)}\n`, { mode: 0o600 });
  }
} catch (erro) {
  console.error(`Nao foi possivel preparar o benchmark: ${erro.message}`);
  process.exitCode = 1;
}
