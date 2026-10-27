// Copyright (c) 2026 Rian Carlos Valcanaia - Licensed under MIT License
//
// Transferencias (cc_transferencia e cc_ibc): configuracao do processo,
// solicitacao, acompanhamento do ack da consulta ao Indy e avanco do pedido.
// O relay do pacote e do ack e feito pelo relayer (make up-relayer).

const fs = require('fs');
const express = require('express');
const { submit, consulta } = require('../src/fabric');
const indy = require('../src/indy');
const { relayer, didDetran } = require('../src/config');

const router = express.Router();
const PORTA = 'detran';

// channel do path de consulta, lido do home do relayer (feito pelo
// make channel-consulta)
function canalDaConsulta() {
  try {
    const cfg = JSON.parse(fs.readFileSync(relayer.config, 'utf8'));
    return cfg.paths?.[relayer.pathConsulta]?.src?.['channel-id'] || '';
  } catch {
    return '';
  }
}

router.get('/config', async (req, res) => {
  let atual = null;
  try {
    atual = await consulta('cc_transferencia', 'ConsultarConfig');
  } catch {
    // sem config ainda
  }
  res.json({ atual, canalSugerido: canalDaConsulta(), didDetran });
});

router.post('/config', async (req, res) => {
  const cfg = {
    portaIBC: PORTA,
    canalIndy: req.body.canalIndy || canalDaConsulta(),
    didDetran,
    contaXRPLDetran: req.body.contaXRPLDetran || 'rDetranTaxa',
    taxaDetran: String(req.body.taxaDetran || '1000000'),
    timeoutPacoteSeg: Number(req.body.timeoutPacoteSeg || 600),
    prazoPagamentoSeg: Number(req.body.prazoPagamentoSeg || 86400),
  };
  if (!cfg.canalIndy) {
    return res.status(400).json({ erro: 'channel de consulta nao encontrado: rode make channel-consulta' });
  }
  try {
    await submit('cc_transferencia', 'Configurar', JSON.stringify(cfg));
    res.json({ ok: true, config: cfg });
  } catch (err) {
    res.status(400).json({ erro: err.message });
  }
});

router.get('/pedidos', async (req, res) => {
  try {
    res.json(await consulta('cc_transferencia', 'ListarPedidos'));
  } catch (err) {
    res.status(500).json({ erro: err.message });
  }
});

// pedido + estado do ack da consulta ao Indy (com a RespostaConsulta decodificada)
router.get('/pedidos/:id', async (req, res) => {
  try {
    const pedido = await consulta('cc_transferencia', 'ConsultarPedido', req.params.id);
    const cfg = await consulta('cc_transferencia', 'ConsultarConfig');
    const ack = await consulta('cc_ibc', 'QueryAck', cfg.portaIBC, cfg.canalIndy, pedido.seqConsulta);
    if (ack.ack) {
      const bruto = Buffer.from(ack.ack, 'base64').toString('utf8');
      try {
        ack.resposta = JSON.parse(bruto);
      } catch {
        ack.resposta = bruto;
      }
    }
    res.json({ pedido, ack });
  } catch (err) {
    res.status(404).json({ erro: err.message });
  }
});

// o servico verifica as VPs fora da chain e informa os hashes dos documentos
// dos DIDs; aqui eles sao lidos do registro, como o servico faria
router.post('/pedidos', async (req, res) => {
  const { placa, didComprador, cnhVendedor, cnhComprador, valorVeiculo, contaXRPLVendedor, contaXRPLComprador } = req.body;
  try {
    const veiculo = await consulta('cc_veiculo', 'GetVeiculo', placa);
    const vendedor = await indy.lerDID(veiculo.didProprietario);
    const comprador = await indy.lerDID(didComprador);
    const credenciais = [
      { id: cnhVendedor, papel: 'CNH_VENDEDOR' },
      { id: cnhComprador, papel: 'CNH_COMPRADOR' },
      { id: veiculo.vcCRLVID, papel: 'CRLV_VIGENTE' },
    ];
    const id = await submit(
      'cc_transferencia', 'SolicitarTransferencia',
      placa, veiculo.didProprietario, didComprador, vendedor.hashDoc, comprador.hashDoc,
      JSON.stringify(credenciais), String(valorVeiculo),
      contaXRPLVendedor || 'rVendedor', contaXRPLComprador || 'rComprador',
    );
    res.json({ ok: true, pedidoID: id });
  } catch (err) {
    res.status(400).json({ erro: err.message });
  }
});

router.post('/pedidos/:id/avancar', async (req, res) => {
  try {
    const estado = await submit('cc_transferencia', 'AvancarPedido', req.params.id);
    res.json({ ok: true, estado });
  } catch (err) {
    res.status(400).json({ erro: err.message });
  }
});

module.exports = router;
