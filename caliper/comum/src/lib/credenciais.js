// Cliente do servico AnonCreds do Detran, como o front: pedido de prova do
// papel, prova da carteira e pagamento. A verificacao fica no cc_transferencia.
const { performance } = require('perf_hooks');

function servicoCredenciais(url, timeoutMs) {
  async function chamar(caminho, corpo) {
    const resposta = await fetch(url + caminho, {
      method: corpo === undefined ? 'GET' : 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: corpo === undefined ? undefined : JSON.stringify(corpo),
      signal: AbortSignal.timeout(timeoutMs),
    });
    const dados = await resposta.json().catch(() => ({}));
    // Nao repassa o corpo: pode conter dados das credenciais.
    if (!resposta.ok) throw new Error(`servico de credenciais respondeu ${resposta.status}`);
    return dados;
  }
  return {
    saude: () => chamar('/saude'),
    pedido: (papel, placa) => chamar('/pedidos', { papel, placa }),
    provar: (carteira, pedido) => chamar('/provar', { carteira, pedido }),
    // transacao EVM assinada pela carteira do comprador, dentro da VP
    pagar: (carteira, idPagamento, destino, valor) => chamar('/pagar', { carteira, idPagamento, destino, valor }),
  };
}

// Provas do vendedor (com a placa) e do comprador para o SolicitarTransferencia.
// tempos (opcional) acumula pedidos_ms e provas_ms.
async function provasDoPar(servico, par, tempos = {}) {
  const provas = {};
  tempos.pedidos_ms = 0;
  tempos.provas_ms = 0;
  for (const [papel, carteira, placa] of [
    ['vendedor', par.vendedor.nome, par.placa],
    ['comprador', par.comprador.nome, undefined],
  ]) {
    const t0 = performance.now();
    const { id, pedido } = await servico.pedido(papel, placa);
    const t1 = performance.now();
    const r = await servico.provar(carteira, pedido);
    tempos.pedidos_ms += t1 - t0;
    tempos.provas_ms += performance.now() - t1;
    provas[papel] = JSON.stringify({ pedido: id, prova: r.prova, assinatura: r.assinatura });
  }
  return provas;
}

module.exports = { servicoCredenciais, provasDoPar };
