// Copyright (c) 2026 Rian Carlos Valcanaia - Licensed under MIT License
//
// Transferencias (cc_transferencia): solicitacao e leitura dos pedidos. A
// configuracao do processo e feita na subida (make configurar-processo).
// A solicitacao so chega ao Fabric se as provas AnonCreds do vendedor e do
// comprador forem aceitas pelo servico de credenciais; o Fabric recebe so os
// DIDs e as CredDefs usadas (ids e hashes) e o pedido ja nasce aguardando o
// pagamento.

const express = require('express');
const { submit, consulta } = require('../src/fabric');
const credenciais = require('../src/credenciais');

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
    // CredDefs das duas provas, sem repetir (a CNH aparece nas duas)
    const credDefs = [];
    for (const c of [...vendedor.veredito.credDefs, ...comprador.veredito.credDefs]) {
      if (!credDefs.some((x) => x.id === c.id)) credDefs.push({ id: c.id, hash: c.hash });
    }

    const id = await submit(
      'cc_transferencia', 'SolicitarTransferencia',
      placa, veiculo.didProprietario, didComprador,
      'ANONCREDS', JSON.stringify(credDefs), String(valorVeiculo),
      contaXRPLVendedor || 'rVendedor', contaXRPLComprador || 'rComprador',
    );
    res.json({ ok: true, pedidoID: id, verificacao });
  } catch (err) {
    res.status(400).json({ erro: err.message });
  }
});

module.exports = router;
