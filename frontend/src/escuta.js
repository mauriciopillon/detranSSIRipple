// Copyright (c) 2026 Rian Carlos Valcanaia - Licensed under MIT License
//
// Escuta do pacote da emissao da nova CRLV: o cc_ibc emite AckRecebido quando o
// relayer entrega o ack do DetranEmissor e PacoteTimeout quando o pacote expira
// sem chegar. O backend acha o pedido pela sequencia (PedidoPorSequencia) e
// chama o ConcluirTransferencia ou, no timeout, o ReenviarEmissao (o pagamento
// ja foi feito: a CRLV tem de sair).
//
// A cada conexao trata tambem os pedidos que ja estavam em AGUARDANDO_CRLV,
// para nao perder um ack ou timeout entregue com o front fora do ar. Sem rede,
// tenta de novo depois de INTERVALO_MS.

const { submit, consulta, eventos, reiniciar } = require('./fabric');

const INTERVALO_MS = 5000;
const situacao = { conectada: false, ultimo: null, reenvio: null, erro: null };

const log = (msg) => console.log(`[escuta] ${msg}`);

// ACK_INDISPONIVEL pendente: o ack ainda nao chegou, o evento conclui depois;
// TIMEOUT: o pacote expirou e o pedido de emissao vai de novo
async function concluir(pedidoID, origem) {
  try {
    await submit('cc_transferencia', 'ConcluirTransferencia', pedidoID);
    situacao.ultimo = { pedidoID, origem, em: new Date().toISOString() };
    log(`${pedidoID} concluido (${origem})`);
  } catch (err) {
    if (err.message.includes('TIMEOUT')) return reenviar(pedidoID, origem);
    if (!err.message.includes('ACK_INDISPONIVEL')) log(`${pedidoID}: ${err.message}`);
  }
}

// SEM_TIMEOUT: o pacote atual nao expirou (evento de um pacote ja reenviado)
async function reenviar(pedidoID, origem) {
  try {
    await submit('cc_transferencia', 'ReenviarEmissao', pedidoID);
    situacao.reenvio = { pedidoID, origem, em: new Date().toISOString() };
    log(`${pedidoID}: pedido de emissao reenviado (${origem})`);
  } catch (err) {
    if (!err.message.includes('SEM_TIMEOUT')) log(`${pedidoID}: ${err.message}`);
  }
}

async function pendentes() {
  const pedidos = await consulta('cc_transferencia', 'ListarPedidos');
  for (const p of pedidos.filter((x) => x.estado === 'AGUARDANDO_CRLV')) {
    await concluir(p.id, 'pendente');
  }
}

const ACOES = { AckRecebido: concluir, PacoteTimeout: reenviar };

async function tratar(evento, portaEmissao) {
  const acao = ACOES[evento.eventName];
  if (!acao) return;
  const { porta, canal, sequencia } = JSON.parse(new TextDecoder().decode(evento.payload));
  if (porta !== portaEmissao) return;
  const pedidoID = await consulta('cc_transferencia', 'PedidoPorSequencia', canal, String(sequencia));
  await acao(pedidoID, `${evento.eventName} ${canal}/${sequencia}`);
}

async function escutar() {
  const { portaEmissao } = await consulta('cc_transferencia', 'ConsultarConfig');
  const iter = await eventos('cc_ibc');
  situacao.conectada = true;
  situacao.erro = null;
  log(`escutando o AckRecebido e o PacoteTimeout do cc_ibc (porta ${portaEmissao})`);
  try {
    await pendentes();
    for await (const evento of iter) {
      try {
        await tratar(evento, portaEmissao);
      } catch (err) {
        log(`evento ${evento.eventName}: ${err.message}`);
      }
    }
  } finally {
    iter.close();
    situacao.conectada = false;
  }
}

function iniciar() {
  const ciclo = async () => {
    try {
      await escutar();
    } catch (err) {
      // rede fora ou recriada: a proxima tentativa abre outra conexao
      situacao.erro = err.message;
      reiniciar();
    }
    setTimeout(ciclo, INTERVALO_MS);
  };
  ciclo();
}

module.exports = { iniciar, situacao };
