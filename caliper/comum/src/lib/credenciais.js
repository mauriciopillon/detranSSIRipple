// Cliente do servico AnonCreds do Detran, como o front: pedido de prova do
// papel, prova da carteira, verificacao (atestado) e pagamento. O
// cc_transferencia confere a assinatura do atestado, sem chamar o servico.
const { performance } = require('perf_hooks');
const { motivoErro } = require('./fabric');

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
    if (!resposta.ok) {
      const erro = new Error(`servico de credenciais respondeu ${resposta.status}`);
      erro.status = resposta.status;
      throw erro;
    }
    return dados;
  }
  return {
    saude: () => chamar('/saude'),
    pedido: (papel, placa) => chamar('/pedidos', { papel, placa }),
    provar: (carteira, pedido) => chamar('/provar', { carteira, pedido }),
    verificar: (pedido, prova, assinatura) => chamar('/verificar', { pedido, prova, assinatura }),
    // transacao EVM assinada pela carteira do comprador, dentro da VP
    pagar: (carteira, idPagamento, destino, valor) => chamar('/pagar', { carteira, idPagamento, destino, valor }),
  };
}

// Provas do vendedor e do comprador, os dois com a placa no pedido (a
// assinatura do titular cobre papel e placa). tempos (opcional) acumula
// pedidos_ms e provas_ms.
async function provasDoPar(servico, par, tempos = {}) {
  const provas = {};
  tempos.pedidos_ms = 0;
  tempos.provas_ms = 0;
  for (const [papel, carteira] of [['vendedor', par.vendedor.nome], ['comprador', par.comprador.nome]]) {
    const t0 = performance.now();
    const { id, pedido } = await servico.pedido(papel, par.placa);
    const t1 = performance.now();
    const r = await servico.provar(carteira, pedido);
    tempos.pedidos_ms += t1 - t0;
    tempos.provas_ms += performance.now() - t1;
    provas[papel] = { pedido: id, prova: r.prova, assinatura: r.assinatura };
  }
  return provas;
}

// Verificacao das duas provas pelo servico (em paralelo) antes da transacao:
// devolve os atestados (vereditos assinados) do SolicitarTransferencia. Recusa
// com o codigo do motivo; PROVA_DESATUALIZADA refaz as provas (comProvasAtuais).
async function atestadosDoPar(servico, provas) {
  const papeis = ['vendedor', 'comprador'];
  const vereditos = await Promise.all(papeis.map(async (papel) => {
    const { pedido, prova, assinatura } = provas[papel];
    try {
      return await servico.verificar(pedido, prova, assinatura);
    } catch (erro) {
      const codigo = erro.status && erro.status !== 503 ? 'VERIFICACAO_FALHOU' : 'SERVICO_INDISPONIVEL';
      throw new Error(`${codigo}: ${papel}: ${erro.message}`);
    }
  }));
  const atestados = {};
  papeis.forEach((papel, i) => {
    const v = vereditos[i];
    if (!v.valida) throw new Error(`${v.desatualizada ? 'PROVA_DESATUALIZADA' : 'PROVA_RECUSADA'}: ${papel}: ${v.motivo}`);
    atestados[papel] = JSON.stringify(v.atestado);
  });
  return atestados;
}

// Gera as provas, verifica e envia. Se o registro de revogacao ganhou uma
// entrada entre a prova e a verificacao (PROVA_DESATUALIZADA), nada foi gravado:
// refaz as provas com o estado novo e tenta de novo. A verificacao continua
// exigindo o estado mais recente. registro.reprovas conta as provas refeitas.
const TENTATIVAS_PROVA = 3;

async function comProvasAtuais(gerar, enviar, registro = {}) {
  for (let tentativa = 1; ; tentativa += 1) {
    const provas = await gerar();
    try {
      return await enviar(provas);
    } catch (erro) {
      if (tentativa >= TENTATIVAS_PROVA || motivoErro(erro) !== 'PROVA_DESATUALIZADA') throw erro;
      registro.reprovas = tentativa;
    }
  }
}

module.exports = { servicoCredenciais, provasDoPar, atestadosDoPar, comProvasAtuais };
