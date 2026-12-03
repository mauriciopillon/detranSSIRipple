// Parametros dos cenarios com rodadas por taxa (test-params.json): authnz, emissao e fluxo.
const fs = require('fs');
const path = require('path');

const inteiroPositivo = (valor) => Number.isSafeInteger(valor) && valor > 0;

// exigidos: campos de configs que o cenario exige; todo campo *Ms (prazo em ms)
// tem de ser inteiro positivo.
function lerParametros(pasta, exigidos = []) {
  const parametros = JSON.parse(fs.readFileSync(path.join(pasta, 'test-params.json'), 'utf8'));
  const config = parametros.configs || {};
  // na baia o servico esta em outra maquina (caliper/Makefile, HOST_INDY)
  if (process.env.CALIPER_SERVICO_URL) config.servicoUrl = process.env.CALIPER_SERVICO_URL;
  if (!inteiroPositivo(config.workers)) throw new Error('workers deve ser inteiro positivo.');
  if (!Array.isArray(config.rodadas) || !config.rodadas.length) throw new Error('rodadas deve ser uma lista.');
  for (const rodada of config.rodadas) {
    if (!(rodada.tps > 0) || !Number.isSafeInteger(rodada.tx) || rodada.tx < config.workers ||
        rodada.tx % config.workers) {
      throw new Error('Cada rodada precisa de tps > 0 e tx multiplo de workers.');
    }
  }
  if (!/^[1-9][0-9]*$/.test(config.valorVeiculo || '')) throw new Error('valorVeiculo deve ser inteiro positivo em string.');
  if (!['http:', 'https:'].includes(new URL(config.servicoUrl).protocol)) throw new Error('servicoUrl invalido.');
  for (const campo of ['timeoutMs', ...exigidos]) {
    if (config[campo] === undefined) throw new Error(`${campo} ausente em configs.`);
  }
  for (const [campo, valor] of Object.entries(config)) {
    if (campo.endsWith('Ms') && !inteiroPositivo(valor)) throw new Error(`${campo} deve ser inteiro positivo.`);
  }
  for (const campo of ['mean', 'median', 'p95', 'p99']) {
    if (typeof parametros.metrics?.[campo] !== 'boolean') throw new Error(`metrics.${campo} deve ser booleano.`);
  }
  return parametros;
}

// Um par por transacao: o total de pares e a soma das rodadas.
const totalTransacoes = (config) => config.rodadas.reduce((soma, r) => soma + r.tx, 0);

module.exports = { lerParametros, totalTransacoes };
