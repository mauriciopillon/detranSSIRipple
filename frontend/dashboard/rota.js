// Copyright (c) 2026 Rian Carlos Valcanaia - Licensed under MIT License
//
// API do dashboard: repassa ao Prometheus da observabilidade so consultas
// fixas (nenhuma PromQL vem do navegador; o navegador so escolhe a janela,
// entre valores permitidos).
//   GET /api/dashboard/estado          valores atuais: redes, componentes e a
//                                      ultima execucao de cada cenario do Caliper
//   GET /api/dashboard/series?janela=  series dos graficos (300, 900 ou 3600 s)
//
// Metricas (definicoes da Q20): TPS = transacoes com sucesso/s (janela de
// 10 s); razao de vazao = TPS / taxa de envio; razao de sucesso = sucessos /
// finalizadas; p95 por histograma; CPU e memoria por container somados por
// componente.

const express = require('express');
const { prometheus } = require('../src/config');

const router = express.Router();
const JANELAS = new Set([300, 900, 3600]);
const PRAZO_MS = 4000;

// --------------------------- Prometheus ---------------------------

async function consultar(caminho, parametros) {
  const url = `${prometheus.url}/api/v1/${caminho}?${new URLSearchParams(parametros)}`;
  const resposta = await fetch(url, { signal: AbortSignal.timeout(PRAZO_MS) });
  const corpo = await resposta.json().catch(() => ({}));
  if (!resposta.ok || corpo.status !== 'success') {
    throw new Error(`Prometheus respondeu ${resposta.status}`);
  }
  return corpo.data.result;
}

const instantanea = (query) => consultar('query', { query });
const valor = (serie) => (serie ? Number(serie.value[1]) : null);
const numero = (v) => (Number.isFinite(v) ? v : null);

// rotulos que entram numa consulta so com caracteres seguros
const SEGURO = /^[A-Za-z0-9._-]+$/;

// ---------------------------- Redes -------------------------------

const REDES = [
  {
    rede: 'Fabric', job: 'fabric',
    altura: 'max(ledger_blockchain_height{job="fabric",papel="peer"})',
    tps: 'sum(rate(ledger_transaction_count{job="fabric",papel="peer"}[30s]))',
    blocos: 'max(deriv(ledger_blockchain_height{job="fabric",papel="peer"}[30s]))',
  },
  {
    rede: 'Indy-Besu', job: 'indy_besu',
    altura: 'max(ethereum_blockchain_height{job="indy_besu"})',
    tps: 'max(rate(besu_blockchain_chain_head_transaction_count_counter_total{job="indy_besu"}[30s]))',
    blocos: 'max(deriv(ethereum_blockchain_height{job="indy_besu"}[30s]))',
  },
  {
    rede: 'XRPLEVM', job: 'xrplevm',
    altura: 'max(cometbft_consensus_height{job="xrplevm"})',
    tps: 'max(rate(cometbft_consensus_total_txs{job="xrplevm"}[30s]))',
    blocos: 'max(deriv(cometbft_consensus_height{job="xrplevm"}[30s]))',
  },
];

async function redes() {
  return Promise.all(REDES.map(async (r) => {
    const [altura, tps, blocos, nos] = await Promise.all([
      instantanea(r.altura), instantanea(r.tps), instantanea(r.blocos),
      instantanea(`up{job="${r.job}"}`),
    ]);
    return {
      rede: r.rede,
      altura: numero(valor(altura[0])),
      tps: numero(valor(tps[0])),
      blocos_s: numero(valor(blocos[0])),
      nos_up: nos.filter((s) => valor(s) === 1).length,
      nos_total: nos.length,
    };
  }));
}

// ------------------------- Componentes ----------------------------

// Componente de cada container, pelo projeto compose ou pelo nome.
const COMPONENTES = ['Fabric', 'Indy-Besu', 'XRPLEVM', 'Relayers', 'Serviço', 'Oráculo', 'Outros'];

function componente(metric) {
  const nome = metric.name || '';
  const projeto = metric.container_label_com_docker_compose_project || '';
  if (nome === 'detran_servico') return 'Serviço';
  if (nome === 'detran_oraculo') return 'Oráculo';
  if (projeto.startsWith('detrannetwork') || nome.startsWith('cc_')) return 'Fabric';
  if (projeto === 'detran-indy' || nome.startsWith('indy_besu')) return 'Indy-Besu';
  if (projeto === 'detran-xrplevm') return 'XRPLEVM';
  if (projeto === 'detran-relayer' || nome.startsWith('relayer_')) return 'Relayers';
  return 'Outros';
}

const CPU = 'rate(container_cpu_usage_seconds_total{job="recursos"}[30s]) * 100';
const MEMORIA = 'container_memory_working_set_bytes{job="recursos"}';

async function componentes() {
  const [cpu, memoria] = await Promise.all([instantanea(CPU), instantanea(MEMORIA)]);
  const soma = Object.fromEntries(COMPONENTES.map((c) => [c, { componente: c, cpu_pct: 0, memoria_bytes: 0, containers: 0 }]));
  for (const s of cpu) soma[componente(s.metric)].cpu_pct += valor(s) || 0;
  for (const s of memoria) {
    const alvo = soma[componente(s.metric)];
    alvo.memoria_bytes += valor(s) || 0;
    alvo.containers += 1;
  }
  return COMPONENTES.map((c) => soma[c]).filter((c) => c.containers > 0);
}

// --------------------------- Cenarios -----------------------------

// Ultima execucao de cada cenario: o grupo com o push mais recente.
async function ultimasExecucoes() {
  const series = await instantanea('max by (cenario, run) (push_time_seconds{job="caliper"})');
  const ultimas = {};
  for (const s of series) {
    const { cenario, run } = s.metric;
    if (!SEGURO.test(cenario || '') || !SEGURO.test(run || '')) continue;
    if (!ultimas[cenario] || valor(s) > ultimas[cenario].ultimo_push) {
      ultimas[cenario] = { cenario, run, ultimo_push: valor(s) };
    }
  }
  return Object.values(ultimas).sort((a, b) => a.cenario.localeCompare(b.cenario));
}

// Etapas na ordem em que acontecem (pagamento, authnz, emissao e fluxo); total no fim.
const ETAPAS = ['preparacao', 'pedidos', 'provas', 'endosso', 'commit', 'solicitar', 'vp', 'fila_fabric',
  'fila_pagamento', 'commit_fabric', 'enviar', 'ack_pagamento', 'ate_ack', 'observacao', 'fila_emissao',
  'registrar', 'emissao', 'concluir'];
const ordemEtapa = (etapa) => (etapa === 'total' ? 1000 : ETAPAS.includes(etapa) ? ETAPAS.indexOf(etapa) : 500);

const porRotulo = (series, rotulo) => Object.fromEntries(series.map((s) => [s.metric[rotulo], valor(s)]));

async function cenario({ cenario: nome, run, ultimo_push: ultimoPush }) {
  const sel = `cenario="${nome}",run="${run}"`;
  const lat = `detran_caliper_latencia_segundos`;
  const [tps, envio, enviadas, finalizadas, p95Rodada, somaRodada, contRodada, p95Etapa, somaEtapa, contEtapa] =
    await Promise.all([
      instantanea(`sum(rate(detran_caliper_finalizadas_total{${sel},resultado="success"}[10s]))`),
      instantanea(`sum(rate(detran_caliper_enviadas_total{${sel}}[10s]))`),
      instantanea(`sum by (rodada) (detran_caliper_enviadas_total{${sel}})`),
      instantanea(`sum by (rodada, resultado) (detran_caliper_finalizadas_total{${sel}})`),
      instantanea(`histogram_quantile(0.95, sum by (rodada, le) (${lat}_bucket{${sel},etapa="total"}))`),
      instantanea(`sum by (rodada) (${lat}_sum{${sel},etapa="total"})`),
      instantanea(`sum by (rodada) (${lat}_count{${sel},etapa="total"})`),
      instantanea(`histogram_quantile(0.95, sum by (etapa, le) (${lat}_bucket{${sel}}))`),
      instantanea(`sum by (etapa) (${lat}_sum{${sel}})`),
      instantanea(`sum by (etapa) (${lat}_count{${sel}})`),
    ]);

  const rodadas = {};
  const rodada = (r) => (rodadas[r] ||= { rodada: r, enviadas: 0, sucessos: 0, falhas: {}, finalizadas: 0 });
  for (const s of enviadas) rodada(s.metric.rodada).enviadas = valor(s);
  for (const s of finalizadas) {
    const r = rodada(s.metric.rodada);
    r.finalizadas += valor(s);
    if (s.metric.resultado === 'success') r.sucessos += valor(s);
    else r.falhas[s.metric.resultado] = valor(s);
  }
  const p95R = porRotulo(p95Rodada, 'rodada');
  const somaR = porRotulo(somaRodada, 'rodada');
  const contR = porRotulo(contRodada, 'rodada');
  for (const r of Object.values(rodadas)) {
    r.razao_sucesso = r.finalizadas ? r.sucessos / r.finalizadas : null;
    r.p95_total_s = numero(p95R[r.rodada]);
    r.media_total_s = contR[r.rodada] ? somaR[r.rodada] / contR[r.rodada] : null;
  }

  const p95E = porRotulo(p95Etapa, 'etapa');
  const somaE = porRotulo(somaEtapa, 'etapa');
  const etapas = contEtapa.map((s) => s.metric.etapa)
    .map((etapa) => ({
      etapa,
      amostras: valor(contEtapa.find((s) => s.metric.etapa === etapa)),
      p95_s: numero(p95E[etapa]),
      media_s: somaE[etapa] / valor(contEtapa.find((s) => s.metric.etapa === etapa)),
    }))
    .sort((a, b) => ordemEtapa(a.etapa) - ordemEtapa(b.etapa) || a.etapa.localeCompare(b.etapa));

  const vTps = numero(valor(tps[0])) ?? 0;
  const vEnvio = numero(valor(envio[0])) ?? 0;
  const total = Object.values(rodadas).reduce((t, r) => ({ s: t.s + r.sucessos, f: t.f + r.finalizadas }), { s: 0, f: 0 });
  return {
    cenario: nome,
    run,
    ultimo_push: ultimoPush,
    tps: vTps,
    taxa_envio: vEnvio,
    razao_vazao: vEnvio > 0 ? vTps / vEnvio : null,
    razao_sucesso: total.f ? total.s / total.f : null,
    rodadas: Object.values(rodadas).sort((a, b) => a.rodada.localeCompare(b.rodada, undefined, { numeric: true })),
    etapas,
  };
}

router.get('/estado', async (req, res) => {
  try {
    const [r, c, execucoes] = await Promise.all([redes(), componentes(), ultimasExecucoes()]);
    res.json({ prometheus: true, em: Date.now(), redes: r, componentes: c, cenarios: await Promise.all(execucoes.map(cenario)) });
  } catch (err) {
    res.status(503).json({ prometheus: false, erro: `observabilidade indisponivel: ${err.message}` });
  }
});

// ---------------------------- Series ------------------------------

async function faixa(query, inicio, fim, passo) {
  return consultar('query_range', { query, start: inicio, end: fim, step: passo });
}

// Alinha as series no mesmo eixo de tempo (start/step fixos) e soma por grupo.
function alinhar(series, tempos, grupoDe) {
  const indice = new Map(tempos.map((t, i) => [t, i]));
  const grupos = {};
  for (const s of series) {
    const g = grupoDe(s.metric);
    if (!g) continue;
    const linha = (grupos[g] ||= new Array(tempos.length).fill(null));
    for (const [t, v] of s.values) {
      const i = indice.get(Number(t));
      if (i !== undefined) linha[i] = (linha[i] || 0) + Number(v);
    }
  }
  return grupos;
}

router.get('/series', async (req, res) => {
  const janela = Number(req.query.janela || 900);
  if (!JANELAS.has(janela)) return res.status(400).json({ erro: 'janela deve ser 300, 900 ou 3600' });
  const fim = Math.floor(Date.now() / 1000);
  const passo = Math.max(2, Math.round(janela / 180));
  const inicio = fim - janela;
  const tempos = [];
  for (let t = inicio; t <= fim; t += passo) tempos.push(t);
  try {
    const [tps, cpu, memoria, ...nativas] = await Promise.all([
      faixa('sum by (cenario) (rate(detran_caliper_finalizadas_total{resultado="success"}[10s]))', inicio, fim, passo),
      faixa(CPU, inicio, fim, passo),
      faixa(MEMORIA, inicio, fim, passo),
      ...REDES.map((r) => faixa(r.tps, inicio, fim, passo)),
    ]);
    const tpsRedes = {};
    REDES.forEach((r, i) => { tpsRedes[r.rede] = alinhar(nativas[i], tempos, () => r.rede)[r.rede] || null; });
    const memMiB = alinhar(memoria, tempos, componente);
    for (const linha of Object.values(memMiB)) linha.forEach((v, i) => { if (v !== null) linha[i] = v / 2 ** 20; });
    res.json({
      tempos,
      tps_cenarios: alinhar(tps, tempos, (m) => (SEGURO.test(m.cenario || '') ? m.cenario : null)),
      cpu_componentes: alinhar(cpu, tempos, componente),
      memoria_componentes_mib: memMiB,
      tps_redes: tpsRedes,
    });
  } catch (err) {
    res.status(503).json({ erro: `observabilidade indisponivel: ${err.message}` });
  }
});

module.exports = router;
