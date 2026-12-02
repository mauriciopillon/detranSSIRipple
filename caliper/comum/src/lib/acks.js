// Espera de acks dos pacotes do cc_ibc pelos eventos AckRecebido e
// PacoteTimeout (o mesmo que o front escuta). Sem evento, consulta o QueryAck a
// cada consultaMs: um evento perdido atrasa a observacao, mas nao a impede.
const { performance } = require('perf_hooks');
const { avaliar } = require('./fabric');

const ESTADOS = { AckRecebido: 'ACK', PacoteTimeout: 'TIMEOUT' };
const chave = (porta, canal, sequencia) => `${porta}/${canal}/${sequencia}`;

async function escutaAcks(fabric, consultaMs) {
  const ibc = fabric.contrato('cc_ibc');
  const iterador = await fabric.eventos('cc_ibc');
  const chegados = new Map(); // chave -> { estado, em }
  const esperando = new Map(); // chave -> acordar
  let fechado = false;

  function registrar(k, estado) {
    if (chegados.has(k)) return;
    chegados.set(k, { estado, em: performance.now() });
    const acordar = esperando.get(k);
    if (acordar) acordar();
  }

  (async () => {
    try {
      for await (const evento of iterador) {
        const estado = ESTADOS[evento.eventName];
        if (!estado) continue;
        const { porta, canal, sequencia } = JSON.parse(Buffer.from(evento.payload).toString('utf8'));
        registrar(chave(porta, canal, sequencia), estado);
      }
    } catch (erro) {
      // iterador fechado ou conexao perdida: segue so com as consultas
      if (!fechado) console.error(`[acks] eventos do cc_ibc interrompidos: ${erro.code ?? ''} ${erro.message}`);
    }
  })();

  // Devolve { estado: ACK | TIMEOUT | PRAZO_LOCAL, em, consultas }; em e o
  // performance.now() da observacao.
  async function esperar(porta, canal, sequencia, prazoMs) {
    const k = chave(porta, canal, sequencia);
    const limite = performance.now() + prazoMs;
    let consultas = 0;
    while (!chegados.has(k)) {
      const resta = limite - performance.now();
      if (resta <= 0) return { estado: 'PRAZO_LOCAL', em: performance.now(), consultas };
      await new Promise((acordar) => {
        const timer = setTimeout(acordar, Math.min(consultaMs, resta));
        esperando.set(k, () => { clearTimeout(timer); acordar(); });
      });
      esperando.delete(k);
      if (!chegados.has(k)) {
        consultas += 1;
        const r = await avaliar(ibc, 'QueryAck', [porta, canal, String(sequencia)]);
        if (r.estado !== 'PENDENTE') registrar(k, r.estado);
      }
    }
    const resultado = chegados.get(k);
    chegados.delete(k);
    return { ...resultado, consultas };
  }

  return { esperar, fechar: () => { fechado = true; iterador.close(); } };
}

module.exports = { escutaAcks };
