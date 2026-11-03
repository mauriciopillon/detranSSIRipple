// Copyright (c) 2026 Rian Carlos Valcanaia - Licensed under MIT License
//
// Cliente do servico AnonCreds do Detran (credenciais/, make up-servico):
// artefatos, carteiras de teste, emissao, revogacao, pedidos de prova e
// provas (a verificacao e feita pelo cc_transferencia).

const { credenciais } = require('./config');

async function chamar(metodo, caminho, corpo) {
  let res;
  try {
    res = await fetch(credenciais.url + caminho, {
      method: metodo,
      headers: { 'Content-Type': 'application/json' },
      body: corpo === undefined ? undefined : JSON.stringify(corpo),
    });
  } catch {
    throw new Error(`servico de credenciais fora do ar em ${credenciais.url} (make up-servico)`);
  }
  let dados;
  try {
    dados = await res.json();
  } catch {
    dados = { erro: `resposta invalida do servico (${res.status})` };
  }
  if (!res.ok) {
    throw new Error(dados.erro || `servico de credenciais respondeu ${res.status}`);
  }
  return dados;
}

const get = (caminho) => chamar('GET', caminho);
const post = (caminho, corpo) => chamar('POST', caminho, corpo || {});

// pedido de prova do papel -> prova da carteira de teste. Devolve
// { prova: { pedido, prova, assinatura }, usadas }: a prova vai como esta para
// o cc_transferencia, que a verifica pelo servico; a carteira que nao consegue
// provar devolve { erro }
async function provarParte(papel, carteira, placa) {
  const { id, pedido } = await post('/pedidos', { papel, placa });
  try {
    const r = await post('/provar', { carteira, pedido });
    return { prova: { pedido: id, prova: r.prova, assinatura: r.assinatura }, usadas: r.usadas };
  } catch (err) {
    return { erro: `a carteira ${carteira} nao conseguiu provar: ${err.message}` };
  }
}

module.exports = { get, post, provarParte };
