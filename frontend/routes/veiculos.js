// Copyright (c) 2026 Rian Carlos Valcanaia - Licensed under MIT License
//
// Veiculos (cc_veiculo): cadastro, listagem e consulta por placa.

const express = require('express');
const { submit, consulta } = require('../src/fabric');

const router = express.Router();

router.get('/', async (req, res) => {
  try {
    res.json(await consulta('cc_veiculo', 'ListarVeiculos'));
  } catch (err) {
    res.status(500).json({ erro: err.message });
  }
});

router.get('/:placa', async (req, res) => {
  try {
    res.json(await consulta('cc_veiculo', 'GetVeiculo', req.params.placa));
  } catch (err) {
    res.status(404).json({ erro: err.message });
  }
});

router.post('/', async (req, res) => {
  const { placa, modelo, anoFabricacao, cor, didProprietario, vcCRLVID } = req.body;
  try {
    await submit('cc_veiculo', 'CriarVeiculo', placa, modelo, anoFabricacao, cor, didProprietario, vcCRLVID);
    res.json({ ok: true, placa });
  } catch (err) {
    res.status(400).json({ erro: err.message });
  }
});

module.exports = router;
