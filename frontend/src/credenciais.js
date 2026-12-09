// Copyright (c) 2026 Rian Carlos Valcanaia - Licensed under MIT License
//
// Cliente do servico AnonCreds do Detran (credenciais/, make up-servico):
// artefatos, carteiras de teste, emissao, revogacao, pedidos de prova, provas
// e verificacao (o atestado devolvido vai ao cc_transferencia, que confere a
// assinatura do servico).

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

// pedido de prova do papel (com a placa: a carteira assina papel, placa e
// nonce) -> prova da carteira de teste. Devolve
// { prova: { pedido, prova, assinatura }, usadas }; a carteira que nao consegue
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

// verificacao da prova pelo servico: { atestado } se aceita; recusada,
// { codigo, motivo } (PROVA_DESATUALIZADA: a prova pode ser refeita)
async function verificarParte(prova) {
  const v = await post('/verificar', prova);
  if (v.valida) return { atestado: v.atestado };
  return { codigo: v.desatualizada ? 'PROVA_DESATUALIZADA' : 'PROVA_RECUSADA', motivo: v.motivo };
}

module.exports = { get, post, provarParte, verificarParte };
