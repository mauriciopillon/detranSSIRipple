// Resume apenas dados sanitizados do benchmark; nao consulta as chains.
const fs = require('fs');
const path = require('path');
const { pastaResultados } = require('../src/lib/resultados');
const { lerParametros } = require('../src/lib/parametros');

function distribuicao(valores, metricas) {
  const ordenados = valores.filter(Number.isFinite).sort((a, b) => a - b);
  if (!ordenados.length) return null;
  const percentil = (p) => ordenados[Math.max(0, Math.ceil(p * ordenados.length) - 1)];
  const resultado = { amostras: ordenados.length };
  if (metricas.mean) resultado.media = ordenados.reduce((soma, n) => soma + n, 0) / ordenados.length;
  if (metricas.median) resultado.mediana = ordenados.length % 2 ? ordenados[(ordenados.length - 1) / 2]
    : (ordenados[ordenados.length / 2 - 1] + ordenados[ordenados.length / 2]) / 2;
  if (metricas.p95) resultado.p95 = percentil(0.95);
  if (metricas.p99) resultado.p99 = percentil(0.99);
  return resultado;
}

function resumir(registros, metricas, vazoes = []) {
  const resultado = { operacoes: registros.length };
  if (metricas.paymentResults) {
    resultado.contagens = {};
    for (const reg of registros) resultado.contagens[reg.resultado] = (resultado.contagens[reg.resultado] || 0) + 1;
  }
  if (metricas.throughput) {
    const validas = vazoes.filter((v) => Number.isFinite(v.inicio) && Number.isFinite(v.fim));
    const janela = validas.length ? Math.max(0,
      Math.max(...validas.map((v) => v.fim)) - Math.min(...validas.map((v) => v.inicio))) / 1000 : 0;
    resultado.janela_observada_s = janela;
    resultado.pagamentos_success_por_s = janela ? validas.reduce((soma, v) => soma + v.sucessos, 0) / janela : 0;
  }
  for (const [seletor, campo, saida] of [
    ['preparationLatency', 'preparacao_ms', 'preparacao_ms'],
    ['fabricQueueLatency', 'fila_fabric_ms', 'fila_fabric_ms'],
    ['fabricCommitLatency', 'commit_fabric_ms', 'commit_fabric_ms'],
    ['ackLatency', 'ate_ack_ms', 'envio_ate_ack_ms'],
  ]) {
    if (metricas[seletor]) resultado[saida] = distribuicao(registros.map((r) => r[campo]), metricas);
  }
  if (metricas.ackLatency && metricas.paymentResults) {
    resultado.envio_ate_ack_success_ms = distribuicao(
      registros.filter((r) => r.resultado === 'success').map((r) => r.ate_ack_ms), metricas);
  }
  return resultado;
}

if (require.main === module) {
  const run = process.env.CALIPER_RUN_ID;
  if (!/^[a-zA-Z0-9-]+$/.test(run || '')) throw new Error('CALIPER_RUN_ID ausente/invalido.');
  const pasta = pastaResultados(path.resolve(__dirname, '..'));
  const arquivos = fs.readdirSync(pasta).filter((nome) => nome.startsWith(`pagamento-${run}-worker-`) && nome.endsWith('.jsonl'));
  const registros = arquivos.flatMap((nome) => fs.readFileSync(path.join(pasta, nome), 'utf8')
    .trim().split('\n').filter(Boolean).map((linha) => JSON.parse(linha)));
  const workspace = path.resolve(__dirname, '..');
  const metricas = lerParametros(path.join(workspace, '.runtime')).metrics;
  const runtime = path.join(workspace, '.runtime');
  const arquivosVazao = fs.readdirSync(runtime).filter((nome) =>
    nome.startsWith(`vazao-${run}-worker-`) && nome.endsWith('.json'));
  const vazoes = metricas.throughput ? arquivosVazao.map((nome) =>
    JSON.parse(fs.readFileSync(path.join(runtime, nome), 'utf8'))) : [];
  const resultado = resumir(registros, metricas, vazoes);
  fs.writeFileSync(path.join(pasta, `pagamento-${run}-summary.json`), `${JSON.stringify(resultado, null, 2)}\n`);
  for (const nome of arquivosVazao) fs.unlinkSync(path.join(runtime, nome));
  console.log(`Pagamento: ${resultado.operacoes} operacoes${metricas.paymentResults
    ? `; resultados: ${JSON.stringify(resultado.contagens)}` : ''}`);
}

module.exports = { resumir, distribuicao };
