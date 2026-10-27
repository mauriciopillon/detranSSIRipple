// Copyright (c) 2026 Rian Carlos Valcanaia - Licensed under MIT License
//
// DIDs e VCs no ConsultaPartesTeste (no lugar dos registros do Indy na Fase A).
// O hash do documento do DID e calculado aqui, como o servico faria ao ler o
// documento; as VCs saem emitidas pelo DID do Detran.

const express = require('express');
const indy = require('../src/indy');
const { didDetran } = require('../src/config');

const router = express.Router();

// o ethers embrulha o erro do no; o motivo real fica em err.info.error
function mensagemDoErro(err) {
  return err.info?.error?.message || err.reason || err.shortMessage || err.message;
}

router.get('/dids', async (req, res) => {
  try {
    res.json(await indy.listarDIDs());
  } catch (err) {
    res.status(500).json({ erro: err.message });
  }
});

router.post('/dids', async (req, res) => {
  const { did, documento, ativo } = req.body;
  if (!did || !documento) {
    return res.status(400).json({ erro: 'did e documento sao obrigatorios' });
  }
  try {
    const hashDoc = indy.hashDocumento(documento);
    const tx = await indy.gravarDID(did, ativo !== false, hashDoc);
    res.json({ ok: true, did, hashDoc, tx });
  } catch (err) {
    res.status(400).json({ erro: mensagemDoErro(err) });
  }
});

router.get('/vcs', async (req, res) => {
  try {
    res.json(await indy.listarVCs());
  } catch (err) {
    res.status(500).json({ erro: err.message });
  }
});

router.post('/vcs', async (req, res) => {
  const { id, ativa } = req.body;
  if (!id) {
    return res.status(400).json({ erro: 'id e obrigatorio' });
  }
  try {
    const tx = await indy.gravarVC(id, ativa !== false, didDetran);
    res.json({ ok: true, id, emissor: didDetran, tx });
  } catch (err) {
    res.status(400).json({ erro: mensagemDoErro(err) });
  }
});

module.exports = router;
