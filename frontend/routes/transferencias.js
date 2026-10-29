// Copyright (c) 2026 Rian Carlos Valcanaia - Licensed under MIT License
//
// Transferencias (cc_transferencia e cc_ibc): configuracao do processo,
// solicitacao, acompanhamento do ack da consulta ao Indy e avanco do pedido.
// A solicitacao so chega ao Fabric se as provas AnonCreds do vendedor e do
// comprador forem aceitas pelo servico de credenciais. O relay do pacote e do
// ack e feito pelo relayer (make up-relayer).

const fs = require('fs');
const express = require('express');
const { submit, consulta } = require('../src/fabric');
const credenciais = require('../src/credenciais');
const indy = require('../src/indy');
const { relayer } = require('../src/config');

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
  let didDetran = '';
  try {
    atual = await consulta('cc_transferencia', 'ConsultarConfig');
  } catch {
    // sem config ainda
  }
  try {
    didDetran = await credenciais.didDetran();
  } catch {
    // servico de credenciais fora do ar ou sem artefatos
  }
  res.json({ atual, canalSugerido: canalDaConsulta(), didDetran });
});

router.post('/config', async (req, res) => {
  let didDetran;
  try {
    didDetran = await credenciais.didDetran();
  } catch (err) {
    return res.status(400).json({ erro: `DID do Detran indisponivel: ${err.message}` });
  }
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

router.post('/pedidos', async (req, res) => {
  const { placa, carteiraVendedor, carteiraComprador, valorVeiculo, contaXRPLVendedor, contaXRPLComprador } = req.body;
  const recusa = (etapa, motivo, verificacao) => res.status(422).json({ erro: motivo, etapa, verificacao });
  try {
    const veiculo = await consulta('cc_veiculo', 'GetVeiculo', placa);
    const vendedor = await credenciais.verificarParte('vendedor', carteiraVendedor, placa);
    if (!vendedor.veredito.valida) {
      return recusa('vendedor', `prova do vendedor recusada: ${vendedor.veredito.motivo}`, { vendedor });
    }
    const comprador = await credenciais.verificarParte('comprador', carteiraComprador);
    const verificacao = { vendedor, comprador };
    if (!comprador.veredito.valida) {
      return recusa('comprador', `prova do comprador recusada: ${comprador.veredito.motivo}`, verificacao);
    }

    const didVendedor = vendedor.veredito.titular;
    const didComprador = comprador.veredito.titular;
    if (didVendedor !== veiculo.didProprietario.toLowerCase()) {
      return recusa('regras', `o titular da prova (${didVendedor}) nao e o proprietario de ${placa} (${veiculo.didProprietario})`, verificacao);
    }
    if (didComprador === didVendedor) {
      return recusa('regras', 'comprador e vendedor sao o mesmo DID', verificacao);
    }
    const usada = (parte, tipo) => parte.usadas.find((u) => u.tipo === tipo)?.id;
    const crlv = usada(vendedor, 'CRLV');
    if (crlv !== veiculo.vcCRLVID) {
      return recusa('regras', `CRLV_DIVERGENTE: a CRLV provada (${crlv}) nao e a vigente do veiculo (${veiculo.vcCRLVID})`, verificacao);
    }
    const credenciaisPedido = [
      { id: usada(vendedor, 'CNH'), papel: 'CNH_VENDEDOR' },
      { id: usada(comprador, 'CNH'), papel: 'CNH_COMPRADOR' },
      { id: crlv, papel: 'CRLV_VIGENTE' },
    ];

    // ponte ate a T23: o ConsultaPartesTeste responde o IBC com o que foi aprovado
    const didDetran = await credenciais.didDetran();
    await indy.gravarDID(veiculo.didProprietario, true, vendedor.veredito.hashDocumento);
    await indy.gravarDID(didComprador, true, comprador.veredito.hashDocumento);
    for (const c of credenciaisPedido) {
      await indy.gravarVC(c.id, true, didDetran);
    }

    const id = await submit(
      'cc_transferencia', 'SolicitarTransferencia',
      placa, veiculo.didProprietario, didComprador,
      vendedor.veredito.hashDocumento, comprador.veredito.hashDocumento,
      JSON.stringify(credenciaisPedido), String(valorVeiculo),
      contaXRPLVendedor || 'rVendedor', contaXRPLComprador || 'rComprador',
    );
    res.json({ ok: true, pedidoID: id, verificacao });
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
