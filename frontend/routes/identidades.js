// Copyright (c) 2026 Rian Carlos Valcanaia - Licensed under MIT License
//
// Identidades no Indy-Besu pelo servico AnonCreds do Detran: carteiras de
// teste (DID did:ethr + link secret), emissao e revogacao de CNH e CRLV. Os
// artefatos do Detran sao publicados na subida (make configurar-processo).

const express = require('express');
const credenciais = require('../src/credenciais');

const router = express.Router();

// encaminha ao servico; erro dele vira 400 com a mensagem
function rota(fn) {
  return async (req, res) => {
    try {
      res.json(await fn(req));
    } catch (err) {
      res.status(400).json({ erro: err.message });
    }
  };
}

router.get('/carteiras', rota(() => credenciais.get('/carteiras')));
router.post('/carteiras', rota((req) => credenciais.post('/carteiras', { nome: req.body.nome })));
router.get('/emitidas', rota(() => credenciais.get('/emitidas')));

// saldo da carteira na XRPLEVM, em XRP
router.get('/carteiras/:nome/saldo', rota((req) =>
  credenciais.get(`/carteiras/${encodeURIComponent(req.params.nome)}/saldo`)));

// XRP da alice do genesis para a carteira; sem valor, completa ate 100000 XRP
router.post('/financiar', rota((req) => credenciais.post('/financiar', {
  carteira: req.body.carteira,
  valor: req.body.valor || undefined,
})));

// CNH: categoria e validade; CRLV: placa e validade (AAAA-MM-DD do formulario
// vira AAAAMMDD)
router.post('/emitir', rota((req) => {
  const { tipo, carteira, categoria, placa } = req.body;
  const validade = String(req.body.validade || '').replaceAll('-', '');
  const valores = tipo === 'CNH' ? { categoria, validade } : { placa, validade };
  return credenciais.post('/emitir', { tipo, carteira, valores });
}));

// revoga no registro de revogacao do Indy
router.post('/revogar', rota((req) => {
  const { tipo, indice } = req.body;
  return credenciais.post('/revogar', { tipo, indice: Number(indice) });
}));

module.exports = router;
