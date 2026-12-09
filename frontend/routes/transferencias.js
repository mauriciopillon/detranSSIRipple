// Copyright (c) 2026 Rian Carlos Valcanaia - Licensed under MIT License
//
// Transferencias (cc_transferencia): solicitacao e leitura dos pedidos. A
// configuracao do processo e feita na subida (make configurar-processo).
// Na solicitacao o front coleta as provas AnonCreds das carteiras do vendedor e
// do comprador e as verifica no servico de credenciais, que devolve os
// atestados (vereditos assinados); o cc_transferencia confere a assinatura,
// grava os DIDs e as CredDefs usadas (ids e hashes) e o pedido ja nasce
// aguardando o pagamento.
//
// Pagamento: a carteira do comprador assina a transacao na XRPLEVM (servico de
// credenciais, so na poc) e o Detran envia a VP pelo cc_transferencia; o backend
// registra o resultado quando o ack chega (src/escuta.js). Pago, o
// cc_transferencia pede a nova CRLV ao DetranEmissor por IBC e o backend conclui
// quando o ack da emissao chega; /concluir permite tentar de novo a mao.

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

// pedido e, se ja enviou o pagamento, o estado dele no cc_ibc (entrega e
// resultado na XRPLEVM)
router.get('/pedidos/:id', async (req, res) => {
  try {
    const pedido = await consulta('cc_transferencia', 'ConsultarPedido', req.params.id);
    const pagamento = pedido.seqPagamento > 0
      ? await consulta('cc_ibc', 'ConsultarPagamento', pedido.idPagamento).catch((err) => ({ erro: err.message }))
      : undefined;
    res.json({ pedido, pagamento });
  } catch (err) {
    res.status(404).json({ erro: err.message });
  }
});

// o registro de revogacao pode ganhar uma entrada entre a prova e a verificacao
// (PROVA_DESATUALIZADA, nada gravado): refaz as provas com o estado novo e
// verifica de novo
const TENTATIVAS_PROVA = 3;

router.post('/pedidos', async (req, res) => {
  const { placa, carteiraVendedor, carteiraComprador, valorVeiculo } = req.body;
  try {
    for (let tentativa = 1; ; tentativa += 1) {
      const vendedor = await credenciais.provarParte('vendedor', carteiraVendedor, placa);
      if (vendedor.erro) return res.status(422).json({ erro: vendedor.erro, etapa: 'vendedor' });
      const comprador = await credenciais.provarParte('comprador', carteiraComprador, placa);
      if (comprador.erro) return res.status(422).json({ erro: comprador.erro, etapa: 'comprador' });
      const usadas = { vendedor: vendedor.usadas, comprador: comprador.usadas };

      const [vVendedor, vComprador] = await Promise.all([
        credenciais.verificarParte(vendedor.prova), credenciais.verificarParte(comprador.prova),
      ]);
      const recusa = [['vendedor', vVendedor], ['comprador', vComprador]].find(([, v]) => !v.atestado);
      if (recusa) {
        const [papel, v] = recusa;
        if (tentativa < TENTATIVAS_PROVA && v.codigo === 'PROVA_DESATUALIZADA') continue;
        return res.status(400).json({ erro: `${v.codigo}: ${papel}: ${v.motivo}`, usadas });
      }

      try {
        const id = await submit(
          'cc_transferencia', 'SolicitarTransferencia',
          placa, 'ANONCREDS', JSON.stringify(vVendedor.atestado), JSON.stringify(vComprador.atestado),
          String(valorVeiculo),
        );
        return res.json({ ok: true, pedidoID: id, usadas });
      } catch (err) {
        return res.status(400).json({ erro: err.message, usadas });
      }
    }
  } catch (err) {
    res.status(400).json({ erro: err.message });
  }
});

// pagamento do pedido: a carteira do comprador (achada pelo DID do pedido) assina
// a transacao para a conta do vendedor com o valor do veiculo e a VP vai ao
// cc_transferencia, que confere tudo de novo antes de enviar
router.post('/pedidos/:id/pagar', async (req, res) => {
  try {
    const pedido = await consulta('cc_transferencia', 'ConsultarPedido', req.params.id);
    // so a carteira do DID (indice do servico), sem baixar todas
    if (!/^did:[A-Za-z0-9:._-]+$/.test(pedido.didComprador || '')) {
      return res.status(400).json({ erro: `DID do comprador invalido: ${pedido.didComprador}` });
    }
    // 404 do servico: "nenhuma carteira com o DID ..."
    const carteira = await credenciais.get(`/carteiras/${pedido.didComprador}`);
    const pago = await credenciais.post('/pagar', {
      carteira: carteira.nome,
      idPagamento: pedido.idPagamento,
      destino: pedido.contaXRPLOrigem,
      valor: pedido.valorVeiculo,
    });
    await submit('cc_transferencia', 'EnviarPagamento', req.params.id, JSON.stringify(pago.vp));
    res.json({ ok: true, hash: pago.hash, pedido: await consulta('cc_transferencia', 'ConsultarPedido', req.params.id) });
  } catch (err) {
    res.status(400).json({ erro: err.message });
  }
});

// mesma VP de novo (timeout, erro IBC ou rejected resolvido pelo comprador)
router.post('/pedidos/:id/reenviar-pagamento', async (req, res) => {
  try {
    await submit('cc_transferencia', 'ReenviarPagamento', req.params.id);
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

// estado da escuta dos acks e timeouts (emissao e pagamento)
router.get('/escuta', (req, res) => res.json(escuta.situacao));

module.exports = router;
