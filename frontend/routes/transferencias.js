// Copyright (c) 2026 Rian Carlos Valcanaia - Licensed under MIT License
//
// Transferencias (cc_transferencia): solicitacao e leitura dos pedidos. A
// configuracao do processo e feita na subida (make configurar-processo).
// Na solicitacao o front so coleta as provas AnonCreds das carteiras do
// vendedor e do comprador; o cc_transferencia as verifica pelo servico de
// credenciais, grava os DIDs e as CredDefs usadas (ids e hashes) e o pedido ja
// nasce aguardando o pagamento.
//
// Execucao: o pagamento simulado (ate o pagamento na XRPL existir) pede a nova
// CRLV ao DetranEmissor por IBC; o backend conclui sozinho quando o ack chega
// (src/escuta.js), e /concluir permite tentar de novo a mao.

const express = require('express');
const { submit, consulta } = require('../src/fabric');
const credenciais = require('../src/credenciais');
const escuta = require('../src/escuta');

const router = express.Router();

router.get('/pedidos', async (req, res) => {
  try {
    res.json(await consulta('cc_transferencia', 'ListarPedidos'));
  } catch (err) {
    res.status(500).json({ erro: err.message });
  }
});

router.get('/pedidos/:id', async (req, res) => {
  try {
    res.json({ pedido: await consulta('cc_transferencia', 'ConsultarPedido', req.params.id) });
  } catch (err) {
    res.status(404).json({ erro: err.message });
  }
});

router.post('/pedidos', async (req, res) => {
  const { placa, carteiraVendedor, carteiraComprador, valorVeiculo, contaXRPLVendedor, contaXRPLComprador } = req.body;
  try {
    const vendedor = await credenciais.provarParte('vendedor', carteiraVendedor, placa);
    if (vendedor.erro) return res.status(422).json({ erro: vendedor.erro, etapa: 'vendedor' });
    const comprador = await credenciais.provarParte('comprador', carteiraComprador);
    if (comprador.erro) return res.status(422).json({ erro: comprador.erro, etapa: 'comprador' });
    const usadas = { vendedor: vendedor.usadas, comprador: comprador.usadas };

    try {
      const id = await submit(
        'cc_transferencia', 'SolicitarTransferencia',
        placa, 'ANONCREDS', JSON.stringify(vendedor.prova), JSON.stringify(comprador.prova),
        String(valorVeiculo), contaXRPLVendedor || 'rVendedor', contaXRPLComprador || 'rComprador',
      );
      res.json({ ok: true, pedidoID: id, usadas });
    } catch (err) {
      res.status(400).json({ erro: err.message, usadas });
    }
  } catch (err) {
    res.status(400).json({ erro: err.message });
  }
});

// temporario: substitui o RegistrarPagamento (pagamento na XRPL)
router.post('/pedidos/:id/simular-pagamento', async (req, res) => {
  try {
    await submit('cc_transferencia', 'SimularPagamento', req.params.id);
    res.json({ ok: true, pedido: await consulta('cc_transferencia', 'ConsultarPedido', req.params.id) });
  } catch (err) {
    res.status(400).json({ erro: err.message });
  }
});

router.post('/pedidos/:id/concluir', async (req, res) => {
  try {
    await submit('cc_transferencia', 'ConcluirTransferencia', req.params.id);
    res.json({ ok: true, pedido: await consulta('cc_transferencia', 'ConsultarPedido', req.params.id) });
  } catch (err) {
    res.status(400).json({ erro: err.message });
  }
});

// estado da escuta do AckRecebido
router.get('/escuta', (req, res) => res.json(escuta.situacao));

module.exports = router;
