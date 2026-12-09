// Resumo por rodada (taxa) do cenario do workspace atual, so com dados
// sanitizados dos workers: node resumir.js <campo_ms>... (o primeiro e o total).
// TPS = sucessos / janela (inicio da primeira ate o fim da ultima transacao);
// razao de vazao = TPS / taxa de envio medida; razao de sucesso = sucessos / finalizadas;
// repeticoes = envios endossados de novo por MVCC_READ_CONFLICT, por fase.
// Regime: vazao so entre 10% e 90% dos sucessos (por fim), sem a rampa do inicio
// nem a drenagem do fim; o mesmo por etapa, em cada campo de horario *_em (ex.:
// ack_pagamento_ack_em = saida do pagamento). Precisa de MIN_REGIME sucessos.
const fs = require('fs');
const path = require('path');
const { pastaResultados } = require('../src/lib/resultados');
const { distribuicao } = require('../src/lib/estatistica');

const REGIME_DE = 0.1;
const REGIME_ATE = 0.9;
const MIN_REGIME = 10;

// Vazao entre os quantis REGIME_DE e REGIME_ATE dos horarios (ms): pedidos
// concluidos no trecho / duracao do trecho, em tx/s.
function vazaoRegime(horarios) {
  const t = horarios.filter(Number.isFinite).sort((a, b) => a - b);
  if (t.length < MIN_REGIME) return null;
  const de = Math.floor(REGIME_DE * (t.length - 1));
  const ate = Math.ceil(REGIME_ATE * (t.length - 1));
  const duracao = (t[ate] - t[de]) / 1000;
  return duracao > 0 ? { vazao: (ate - de) / duracao, janela_s: duracao, amostras: ate - de + 1 } : null;
}

function resumirRodada(registros, rodada, metricas, campos, cenario) {
  const inicios = registros.map((r) => r.inicio).filter(Number.isFinite);
  const fins = registros.map((r) => r.fim).filter(Number.isFinite);
  const sucessos = registros.filter((r) => r.resultado === 'success');
  const janela = inicios.length ? (Math.max(...fins) - Math.min(...inicios)) / 1000 : 0;
  const envio = inicios.length > 1 ? (Math.max(...inicios) - Math.min(...inicios)) / 1000 : 0;
  const tps = janela ? sucessos.length / janela : 0;
  const taxaEnvio = envio ? (inicios.length - 1) / envio : null;
  const contagens = {};
  const motivos = {};
  const repeticoes = {};
  for (const r of registros) {
    contagens[r.resultado] = (contagens[r.resultado] || 0) + 1;
    if (r.motivo) motivos[r.motivo] = (motivos[r.motivo] || 0) + 1;
    for (const [campo, n] of Object.entries(r)) {
      const fase = /^repeticoes_(.+)$/.exec(campo)?.[1];
      if (fase) repeticoes[fase] = (repeticoes[fase] || 0) + n;
    }
  }
  const latencias = {};
  for (const campo of campos) latencias[campo] = distribuicao(sucessos.map((r) => r[campo]), metricas);
  const regime = vazaoRegime(sucessos.map((r) => r.fim));
  const marcos = [...new Set(sucessos.flatMap((r) => Object.keys(r).filter((c) => /_em$/.test(c))))].sort();
  const etapas = Object.fromEntries(marcos.map((c) => [c, vazaoRegime(sucessos.map((r) => r[c]))]));
  return {
    rodada: rodada.indice, label: `${cenario}-${rodada.tps}tps`, tps_configurada: rodada.tps,
    finalizadas: registros.length, contagens, motivos, repeticoes,
    janela_s: janela, taxa_envio_medida: taxaEnvio, tps_sucesso: tps,
    razao_vazao: taxaEnvio ? tps / taxaEnvio : null,
    razao_sucesso: registros.length ? sucessos.length / registros.length : null,
    regime: regime && {
      ...regime, razao_vazao: taxaEnvio ? regime.vazao / taxaEnvio : null,
    },
    regime_etapas: etapas,
    latencias_success: latencias,
  };
}

if (require.main === module) {
  const workspace = process.cwd();
  const cenario = path.basename(workspace);
  const campos = process.argv.slice(2);
  const run = process.env.CALIPER_RUN_ID;
  if (!campos.length) throw new Error('Informe os campos de latencia.');
  if (!/^[a-zA-Z0-9-]+$/.test(run || '')) throw new Error('CALIPER_RUN_ID ausente/invalido.');
  const pasta = pastaResultados(workspace);
  const parametros = JSON.parse(fs.readFileSync(path.join(workspace, '.runtime', 'test-params.json'), 'utf8'));
  const registros = fs.readdirSync(pasta)
    .filter((nome) => nome.startsWith(`${cenario}-${run}-worker-`) && nome.endsWith('.jsonl'))
    .flatMap((nome) => fs.readFileSync(path.join(pasta, nome), 'utf8').trim().split('\n').filter(Boolean).map(JSON.parse));
  const rodadas = parametros.configs.rodadas.map((r, indice) => resumirRodada(
    registros.filter((reg) => reg.rodada === indice), { ...r, indice }, parametros.metrics, campos, cenario));
  fs.writeFileSync(path.join(pasta, `${cenario}-${run}-summary.json`), `${JSON.stringify({ run, rodadas }, null, 2)}\n`);
  const s = (ms) => (ms === undefined ? '-' : (ms / 1000).toFixed(2));
  const nomes = campos.map((c) => `p95 ${c.replace(/_ms$/, '')}`);
  console.log(['rodada'.padEnd(16), 'ok/fin', 'TPS  ', 'vazao', 'regime', 'sucesso', ...nomes].join(' | '));
  for (const r of rodadas) {
    const l = r.latencias_success;
    console.log([
      r.label.padEnd(16), `${String(r.contagens.success || 0).padStart(2)}/${String(r.finalizadas).padEnd(3)}`,
      r.tps_sucesso.toFixed(2).padEnd(5), (r.razao_vazao ?? 0).toFixed(2).padEnd(5),
      (r.regime ? r.regime.vazao.toFixed(2) : '-').padEnd(6), (r.razao_sucesso ?? 0).toFixed(2).padEnd(7),
      ...campos.map((c, i) => s(l[c]?.p95).padEnd(nomes[i].length)),
    ].join(' | ') + (Object.keys(r.motivos).length ? `  ${JSON.stringify(r.motivos)}` : '')
      + (Object.keys(r.repeticoes).length ? `  repetidos ${JSON.stringify(r.repeticoes)}` : ''));
  }
  const comEtapas = rodadas.filter((r) => Object.values(r.regime_etapas).some(Boolean));
  if (comEtapas.length) {
    console.log('vazao em regime por etapa (tx/s):');
    for (const r of comEtapas) {
      console.log(`  ${r.label.padEnd(16)} ${Object.entries(r.regime_etapas)
        .map(([c, v]) => `${c.replace(/_em$/, '')} ${v ? v.vazao.toFixed(2) : '-'}`).join(' | ')}`);
    }
  }
}

module.exports = { resumirRodada, vazaoRegime };
