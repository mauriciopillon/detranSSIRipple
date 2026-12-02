const path = require('path');

function nomeRodada() {
  const agora = new Date();
  const partes = Object.fromEntries(new Intl.DateTimeFormat('en-CA', {
    timeZone: 'America/Sao_Paulo', year: 'numeric', month: '2-digit', day: '2-digit',
    hour: '2-digit', minute: '2-digit', second: '2-digit', hourCycle: 'h23',
  }).formatToParts(agora).map(({ type, value }) => [type, value]));
  return `${partes.year}-${partes.month}-${partes.day}_${partes.hour}-${partes.minute}-${partes.second}-${String(agora.getMilliseconds()).padStart(3, '0')}`;
}

function pastaResultados(workspace) {
  const nome = process.env.CALIPER_RESULTS_SUBDIR;
  if (!/^\d{4}-\d{2}-\d{2}_\d{2}-\d{2}-\d{2}-\d{3,6}$/.test(nome || '')) {
    throw new Error('CALIPER_RESULTS_SUBDIR ausente ou invalido.');
  }
  return path.join(workspace, 'results', nome);
}

module.exports = { nomeRodada, pastaResultados };
