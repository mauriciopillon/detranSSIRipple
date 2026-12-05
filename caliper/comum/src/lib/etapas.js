// Etapas de um pedido de transferencia, como o front e a sua escuta fazem,
// compartilhadas pelos conectores emissao e fluxo. Cada etapa grava
// registro.<fase>_ms e, em erro, marca erro.fase (o conector grava erro_<fase>).
const fs = require('fs');
const path = require('path');
const { performance } = require('perf_hooks');
const { conectarFabric, submeter, avaliar, conflitoMvcc } = require('./fabric');
const { adquirirEnvio } = require('./fila-fabric');
const { escutaAcks } = require('./acks');
const { servicoCredenciais, provasDoPar, atestadosDoPar, comProvasAtuais } = require('./credenciais');

function falha(codigo) {
  const erro = new Error(codigo);
  erro.codigo = codigo;
  return erro;
}

async function medir(registro, fase, fn) {
  const inicio = performance.now();
  try {
    return await fn();
  } catch (erro) {
    if (!erro.fase) erro.fase = fase;
    throw erro;
  } finally {
    registro[`${fase}_ms`] = performance.now() - inicio;
  }
}

// Conexao do worker: gateway, cc_transferencia, configuracao do processo
// (portas e canais), escuta dos acks e servico de credenciais.
async function abrirContexto(workspace, config) {
  const rede = JSON.parse(fs.readFileSync(path.join(workspace, '.runtime', 'fabric.json'), 'utf8'));
  const fabric = conectarFabric(rede, config.timeoutMs);
  const contrato = fabric.contrato('cc_transferencia');
  const processo = await avaliar(contrato, 'ConsultarConfig', []);
  for (const canal of [processo.canalPagamento, processo.canalEmissao]) {
    if (!/^channel-\d+$/.test(canal || '')) throw new Error('Canais de pagamento e emissao nao configurados.');
  }
  const acks = await escutaAcks(fabric, config.consultaAckMs);
  return {
    fabric, contrato, processo, acks,
    servico: servicoCredenciais(config.servicoUrl, config.timeoutMs),
    fechar() { acks.fechar(); fabric.fechar(); },
  };
}

// Funcoes que enviam pacote IBC: um envio por canal de cada vez (a sequencia
// do canal entraria em conflito MVCC), como no cenario pagamento.
// O SendPacket tambem le o clientState da contraparte, que o UpdateClient do
// relayer grava; com o relayer no mesmo bloco o commit vem MVCC_READ_CONFLICT.
// Endossa de novo ate TENTATIVAS_ENVIO vezes; registro.repeticoes_<fase>
// conta as repeticoes.
const TENTATIVAS_ENVIO = 3;

async function enviarPeloCanal(ctx, canal, fila, fase, funcao, argumentos, registro) {
  const envio = await medir(registro, `fila_${fila}`, () => adquirirEnvio(ctx.workspace,
    { run: ctx.runId, worker: ctx.worker, canal }, ctx.config.filaTimeoutMs));
  try {
    return await medir(registro, fase, async () => {
      for (let tentativa = 1; ; tentativa += 1) {
        try {
          return await submeter(ctx.contrato, funcao, argumentos);
        } catch (erro) {
          if (tentativa >= TENTATIVAS_ENVIO || !conflitoMvcc(erro)) throw erro;
          registro[`repeticoes_${fase}`] = tentativa;
        }
      }
    });
  } finally {
    envio.liberar();
  }
}

// Grava tambem a sequencia e os horarios absolutos (ms Unix) do commit do envio
// e do ack, para casar com os logs dos relayers e do oraculo.
async function esperarAck(ctx, fase, porta, canal, sequencia, registro) {
  registro[`seq_${fase}`] = Number(sequencia);
  registro[`${fase}_commit_em`] = Date.now();
  await medir(registro, fase, async () => {
    const ack = await ctx.acks.esperar(porta, canal, sequencia, ctx.config.ackTimeoutMs);
    registro[`${fase}_ack_em`] = Date.now();
    registro[`consultas_${fase}`] = ack.consultas;
    if (ack.estado !== 'ACK') throw falha(ack.estado === 'TIMEOUT' ? `TIMEOUT_${fase.toUpperCase()}` : 'PRAZO_LOCAL');
  });
}

const lerPedido = (ctx, pedidoID) => avaliar(ctx.contrato, 'ConsultarPedido', [pedidoID]);

// AuthN/Z: provas das carteiras, verificacao no servico (atestados) e
// SolicitarTransferencia; devolve o id do pedido.
// provas_ms soma as tentativas (prova refeita tambem e tempo da carteira).
async function autorizar(ctx, par, registro) {
  let provasMs = 0;
  const resposta = await comProvasAtuais(
    async () => {
      try {
        return await medir(registro, 'provas', () => provasDoPar(ctx.servico, par));
      } finally {
        provasMs += registro.provas_ms;
        registro.provas_ms = provasMs;
      }
    },
    async (provas) => {
      const atestados = await medir(registro, 'verificar', () => atestadosDoPar(ctx.servico, provas));
      return medir(registro, 'solicitar', () => submeter(ctx.contrato, 'SolicitarTransferencia', [
        par.placa, 'ANONCREDS', atestados.vendedor, atestados.comprador, ctx.config.valorVeiculo,
      ]));
    },
    registro,
  );
  return Buffer.from(resposta).toString('utf8');
}

// Pagamento: VP assinada pela carteira do comprador, EnviarPagamento e ack da XRPLEVM.
// vp_ms e so a assinatura na carteira; a leitura do pedido conta como sistema.
async function pagar(ctx, par, pedidoID, registro) {
  const pedido = await medir(registro, 'ler_pedido', () => lerPedido(ctx, pedidoID));
  const vp = await medir(registro, 'vp', async () => {
    const pago = await ctx.servico.pagar(par.comprador.nome, pedido.idPagamento, pedido.contaXRPLOrigem, pedido.valorVeiculo);
    return pago.vp;
  });
  const { portaPagamento, canalPagamento } = ctx.processo;
  await enviarPeloCanal(ctx, canalPagamento, 'pagamento', 'enviar', 'EnviarPagamento',
    [pedidoID, JSON.stringify(vp)], registro);
  const { seqPagamento } = await lerPedido(ctx, pedidoID);
  await esperarAck(ctx, 'ack_pagamento', portaPagamento, canalPagamento, seqPagamento, registro);
}

// Execucao, como a escuta do front: RegistrarPagamento (envia o pedido de
// emissao), ack do DetranEmissor (CRLV emitida) e ConcluirTransferencia.
// Timeout do pacote conta como falha (sem ReenviarEmissao).
async function executar(ctx, pedidoID, registro) {
  const { portaEmissao, canalEmissao } = ctx.processo;
  const resposta = JSON.parse(Buffer.from(await enviarPeloCanal(ctx, canalEmissao, 'emissao', 'registrar',
    'RegistrarPagamento', [pedidoID], registro)).toString('utf8'));
  if (!resposta.pago) {
    const erro = falha(`PAGAMENTO_${resposta.status}`);
    erro.fase = 'registrar';
    throw erro;
  }
  const { seqEmissao } = await lerPedido(ctx, pedidoID);
  await esperarAck(ctx, 'emissao', portaEmissao, canalEmissao, seqEmissao, registro);
  await medir(registro, 'concluir', () => submeter(ctx.contrato, 'ConcluirTransferencia', [pedidoID]));
}

module.exports = { abrirContexto, autorizar, pagar, executar };
