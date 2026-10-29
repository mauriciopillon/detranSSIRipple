// Copyright (c) 2026 Rian Carlos Valcanaia - Licensed under MIT License
//
// Cliente do servico AnonCreds do Detran (credenciais/, make up-servico):
// artefatos, carteiras de teste, emissao, revogacao, pedidos de prova, provas
// e verificacao.

const { credenciais, didDetranFixo } = require('./config');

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

// DID do Detran: o dos artefatos publicados (DID_DETRAN fixa outro)
async function didDetran() {
  return didDetranFixo || (await get('/artefatos')).did;
}

// pedido de prova do papel -> prova da carteira -> verificacao do Detran.
// Devolve { veredito, usadas }; a carteira que nao consegue provar vira um
// veredito recusado com o motivo dela
async function verificarParte(papel, carteira, placa) {
  const { id, pedido } = await post('/pedidos', { papel, placa });
  let prova;
  try {
    prova = await post('/provar', { carteira, pedido });
  } catch (err) {
    return { veredito: { valida: false, motivo: `a carteira ${carteira} nao conseguiu provar: ${err.message}` }, usadas: [] };
  }
  const veredito = await post('/verificar', { pedido: id, prova: prova.prova, assinatura: prova.assinatura });
  return { veredito, usadas: prova.usadas };
}

module.exports = { get, post, didDetran, verificarParte };
