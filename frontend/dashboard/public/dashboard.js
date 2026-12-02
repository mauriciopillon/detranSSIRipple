// Dashboard da observabilidade: le /api/dashboard (consultas fixas no
// servidor) a cada 3 s (valores) e 5 s (graficos). Cor fixa por entidade.

const CORES = ['--serie-1', '--serie-2', '--serie-3', '--serie-4', '--serie-5', '--serie-6', '--serie-7']
  .map((v) => getComputedStyle(document.documentElement).getPropertyValue(v).trim());
const COR = {
  pagamento: CORES[0], authnz: CORES[1], emissao: CORES[2], fluxo: CORES[3],
  Fabric: CORES[0], 'Indy-Besu': CORES[1], XRPLEVM: CORES[2],
  Relayers: CORES[3], 'Serviço': CORES[4], 'Oráculo': CORES[5], Outros: CORES[6],
};
const ORDEM = ['pagamento', 'authnz', 'emissao', 'fluxo', 'Fabric', 'Indy-Besu', 'XRPLEVM', 'Relayers', 'Serviço', 'Oráculo', 'Outros'];
const cor = (nome) => COR[nome] || CORES[6];

let janela = 900;

// ---------------------------- utilitarios ----------------------------

function el(tag, attrs = {}, ...filhos) {
  const no = document.createElement(tag);
  for (const [k, v] of Object.entries(attrs)) {
    if (k === 'class') no.className = v;
    else if (k === 'style') Object.assign(no.style, v);
    else no.setAttribute(k, v);
  }
  for (const f of filhos.flat()) if (f !== null && f !== undefined) no.append(f instanceof Node ? f : String(f));
  return no;
}

const fmt = (v, casas = 2) => (v === null || v === undefined || Number.isNaN(v) ? '–' : Number(v).toLocaleString('pt-BR', { maximumFractionDigits: casas, minimumFractionDigits: casas }));
const inteiro = (v) => (v === null || v === undefined ? '–' : Number(v).toLocaleString('pt-BR', { maximumFractionDigits: 0 }));
const pct = (v) => (v === null || v === undefined ? '–' : `${fmt(v * 100, 0)}%`);
const seg = (v) => (v === null || v === undefined ? '–' : `${fmt(v, v < 10 ? 2 : 1)} s`);

function ha(segundos) {
  if (segundos < 60) return `há ${Math.round(segundos)} s`;
  if (segundos < 3600) return `há ${Math.round(segundos / 60)} min`;
  return `há ${Math.round(segundos / 3600)} h`;
}

function numero(rotulo, valor) {
  return el('div', { class: 'numero' }, el('div', { class: 'rotulo' }, rotulo), el('div', { class: 'valor' }, valor));
}

function titulo(nome, ...extra) {
  return el('div', { class: 'cartao-titulo' }, el('span', { class: 'marca-cor', style: { background: cor(nome) } }), nome, ...extra);
}

function tabela(cabecalho, linhas, numericas) {
  const th = cabecalho.map((c, i) => el('th', { class: numericas.includes(i) ? 'num' : '' }, c));
  return el('table', { class: 'table table-sm mb-0' },
    el('thead', {}, el('tr', {}, th)),
    el('tbody', {}, linhas.map((l) => el('tr', {}, l.map((c, i) => el('td', { class: numericas.includes(i) ? 'num' : '' }, c))))));
}

// ------------------------------- estado -------------------------------

function desenharRedes(redes) {
  const alvo = document.getElementById('redes');
  alvo.replaceChildren(...redes.map((r) => el('div', { class: 'cartao' },
    titulo(r.rede),
    el('div', { class: 'numeros' },
      numero('Altura', inteiro(r.altura)),
      numero('TPS nativo', fmt(r.tps)),
      numero('Blocos/s', fmt(r.blocos_s)),
      numero('Nós no ar', el('span', { class: r.nos_up === r.nos_total && r.nos_total ? 'estado-bom' : 'estado-ruim' },
        `${r.nos_up}/${r.nos_total}`))))));
}

function desenharCenarios(cenarios, agora) {
  const alvo = document.getElementById('cenarios');
  if (!cenarios.length) {
    alvo.replaceChildren(el('div', { class: 'cartao texto-secundario' },
      'Nenhuma execução do Caliper registrada no Pushgateway (rode make test caliper-<cenário> com a observabilidade no ar).'));
    return;
  }
  alvo.replaceChildren(...cenarios.map((c) => {
    const rodadas = tabela(
      ['Rodada', 'Enviadas', 'Sucesso', 'Falhas', 'Razão de sucesso', 'p95 total', 'Média total'],
      c.rodadas.map((r) => [
        r.rodada, inteiro(r.enviadas), inteiro(r.sucessos),
        Object.entries(r.falhas).map(([k, v]) => `${k}: ${v}`).join(', ') || '0',
        pct(r.razao_sucesso), seg(r.p95_total_s), seg(r.media_total_s),
      ]),
      [1, 2, 4, 5, 6],
    );
    const etapas = tabela(
      ['Etapa (sucessos)', 'Amostras', 'p95', 'Média'],
      c.etapas.map((e) => [e.etapa, inteiro(e.amostras), seg(e.p95_s), seg(e.media_s)]),
      [1, 2, 3],
    );
    const ativo = agora / 1000 - c.ultimo_push < 15;
    return el('div', { class: 'cartao cenario' },
      titulo(c.cenario,
        el('span', { class: 'texto-secundario small fw-normal' },
          `execução ${c.run.slice(0, 8)} · ${ativo ? 'em andamento' : `último envio ${ha(agora / 1000 - c.ultimo_push)}`}`)),
      el('div', { class: 'numeros' },
        numero('TPS agora', fmt(c.tps)),
        numero('Taxa de envio', fmt(c.taxa_envio)),
        numero('Razão de vazão', c.razao_vazao === null ? '–' : fmt(c.razao_vazao)),
        numero('Razão de sucesso', pct(c.razao_sucesso))),
      el('div', { class: 'tabelas' }, rodadas, etapas));
  }));
}

function desenharComponentes(componentes) {
  const alvo = document.getElementById('componentes');
  const linhas = componentes.map((c) => [
    el('span', { class: 'd-inline-flex align-items-center gap-2' }, el('span', { class: 'marca-cor', style: { background: cor(c.componente) } }), c.componente),
    inteiro(c.containers), `${fmt(c.cpu_pct, 1)}%`, `${fmt(c.memoria_bytes / 2 ** 20, 0)} MiB`,
  ]);
  alvo.replaceChildren(...tabela(['Componente', 'Containers', 'CPU (% de um núcleo)', 'Memória'], linhas, [1, 2, 3]).childNodes);
}

function aviso(texto) {
  const a = document.getElementById('aviso');
  a.textContent = texto || '';
  a.classList.toggle('d-none', !texto);
}

async function atualizarEstado() {
  try {
    const resposta = await fetch('/api/dashboard/estado');
    const dados = await resposta.json();
    if (!dados.prometheus) throw new Error(dados.erro);
    aviso('');
    desenharRedes(dados.redes);
    desenharCenarios(dados.cenarios, dados.em);
    desenharComponentes(dados.componentes);
    document.getElementById('atualizado').textContent = `atualizado às ${new Date(dados.em).toLocaleTimeString('pt-BR')}`;
  } catch (err) {
    aviso(`Sem dados da observabilidade (${err.message}). Suba com make up-observabilidade.`);
  }
}

// ------------------------------ graficos ------------------------------

const graficos = {};

function opcoes(largura, nomes, unidade) {
  return {
    width: largura,
    height: 240,
    cursor: { points: { size: 8 } },
    legend: { live: true },
    scales: { x: { time: true }, y: { range: (u, min, max) => [0, Math.max(max * 1.1, 0.1)] } },
    axes: [
      { stroke: '#52606d', grid: { stroke: '#eef1f5', width: 1 }, ticks: { show: false },
        values: (u, vals) => vals.map((v) => new Date(v * 1000).toLocaleTimeString('pt-BR', { hour: '2-digit', minute: '2-digit' })) },
      { stroke: '#52606d', grid: { stroke: '#eef1f5', width: 1 }, ticks: { show: false }, size: 56,
        values: (u, vals) => vals.map((v) => fmt(v, v < 10 ? 1 : 0)) },
    ],
    series: [
      { label: 'Hora', value: (u, v) => (v === null ? '–' : new Date(v * 1000).toLocaleTimeString('pt-BR')) },
      ...nomes.map((n) => ({ label: n, stroke: cor(n), width: 2, points: { show: false },
        value: (u, v) => (v === null ? '–' : `${fmt(v, v < 10 ? 2 : 1)}${unidade}`) })),
    ],
  };
}

function desenharGrafico(id, tempos, grupos, unidade) {
  const alvo = document.getElementById(id);
  const nomes = Object.keys(grupos).filter((n) => grupos[n]).sort((a, b) => {
    const ia = ORDEM.indexOf(a); const ib = ORDEM.indexOf(b);
    return (ia < 0 ? 99 : ia) - (ib < 0 ? 99 : ib) || a.localeCompare(b);
  });
  const dados = [tempos, ...nomes.map((n) => grupos[n])];
  const chave = nomes.join('|');
  const atual = graficos[id];
  if (atual && atual.chave === chave) {
    atual.grafico.setData(dados);
    return;
  }
  if (atual) atual.grafico.destroy();
  alvo.replaceChildren();
  if (!nomes.length) {
    alvo.append(el('div', { class: 'texto-secundario small py-5 text-center' }, 'Sem dados nesta janela.'));
    delete graficos[id];
    return;
  }
  graficos[id] = { chave, grafico: new uPlot(opcoes(alvo.clientWidth, nomes, unidade), dados, alvo) };
}

async function atualizarSeries() {
  try {
    const resposta = await fetch(`/api/dashboard/series?janela=${janela}`);
    const s = await resposta.json();
    if (!resposta.ok) throw new Error(s.erro);
    desenharGrafico('g-tps', s.tempos, s.tps_cenarios, ' tx/s');
    desenharGrafico('g-redes', s.tempos, s.tps_redes, ' tx/s');
    desenharGrafico('g-cpu', s.tempos, s.cpu_componentes, '%');
    desenharGrafico('g-memoria', s.tempos, s.memoria_componentes_mib, ' MiB');
  } catch {
    // o aviso do estado ja informa a falta da observabilidade
  }
}

new ResizeObserver(() => {
  for (const [id, { grafico }] of Object.entries(graficos)) {
    grafico.setSize({ width: document.getElementById(id).clientWidth, height: 240 });
  }
}).observe(document.querySelector('.grade-graficos'));

document.querySelectorAll('[data-janela]').forEach((botao) => botao.addEventListener('click', () => {
  document.querySelectorAll('[data-janela]').forEach((b) => b.classList.toggle('ativo', b === botao));
  janela = Number(botao.dataset.janela);
  atualizarSeries();
}));

atualizarEstado();
atualizarSeries();
setInterval(atualizarEstado, 3000);
setInterval(atualizarSeries, 5000);
