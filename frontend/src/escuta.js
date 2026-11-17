// Copyright (c) 2026 Rian Carlos Valcanaia - Licensed under MIT License
//
// Escuta dos pacotes do cc_ibc: AckRecebido quando o relayer entrega o ack e
// PacoteTimeout quando o pacote expira sem chegar. O backend acha o pedido pela
// sequencia (PedidoPorSequencia) e, conforme a porta:
//   pagamento (fabric-events): RegistrarPagamento; pago, o cc_transferencia ja
//     pede a nova CRLV; timeout ou erro IBC reenviam a mesma VP (o comprador ja
//     autorizou); rejected e reverted ficam para o comprador (front)
//   emissao: ConcluirTransferencia ou, no timeout, ReenviarEmissao (o pagamento
//     ja foi feito: a CRLV tem de sair)
//
// A cada conexao trata tambem os pedidos com pagamento enviado e os em
// AGUARDANDO_CRLV, para nao perder um ack ou timeout entregue com o front fora
// do ar. Sem rede, tenta de novo depois de INTERVALO_MS.

const { submit, consulta, eventos, reiniciar } = require('./fabric');

const INTERVALO_MS = 5000;
const situacao = { conectada: false, ultimo: null, reenvio: null, pagamento: null, erro: null };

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

// PAGAMENTO_PENDENTE: o ack ainda nao chegou; ESTADO_INVALIDO: ja registrado
async function registrar(pedidoID, origem) {
  try {
    const reg = JSON.parse(await submit('cc_transferencia', 'RegistrarPagamento', pedidoID));
    situacao.pagamento = { pedidoID, origem, ...reg, em: new Date().toISOString() };
    log(`${pedidoID}: pagamento ${reg.status}${reg.motivo ? ` (${reg.motivo})` : ''} (${origem})`);
    if (reg.status === 'TIMEOUT' || reg.status === 'ERRO_IBC') {
      await submit('cc_transferencia', 'ReenviarPagamento', pedidoID);
      log(`${pedidoID}: VP do pagamento reenviada`);
    }
  } catch (err) {
    if (!/PAGAMENTO_PENDENTE|ESTADO_INVALIDO/.test(err.message)) log(`${pedidoID}: ${err.message}`);
  }
}

async function pendentes() {
  const pedidos = await consulta('cc_transferencia', 'ListarPedidos');
  for (const p of pedidos.filter((x) => x.estado === 'AGUARDANDO_PAGAMENTO' && x.seqPagamento > 0)) {
    await registrar(p.id, 'pendente');
  }
  for (const p of pedidos.filter((x) => x.estado === 'AGUARDANDO_CRLV')) {
    await concluir(p.id, 'pendente');
  }
}

const ACOES = {
  emissao: { AckRecebido: concluir, PacoteTimeout: reenviar },
  pagamento: { AckRecebido: registrar, PacoteTimeout: registrar },
};

async function tratar(evento, portas) {
  const { porta, canal, sequencia } = JSON.parse(new TextDecoder().decode(evento.payload));
  const tipo = Object.keys(portas).find((t) => portas[t] === porta);
  const acao = tipo && ACOES[tipo][evento.eventName];
  if (!acao) return;
  const pedidoID = await consulta('cc_transferencia', 'PedidoPorSequencia', canal, String(sequencia));
  await acao(pedidoID, `${evento.eventName} ${canal}/${sequencia}`);
}

async function escutar() {
  const { portaEmissao, portaPagamento } = await consulta('cc_transferencia', 'ConsultarConfig');
  const portas = { emissao: portaEmissao, pagamento: portaPagamento };
  const iter = await eventos('cc_ibc');
  situacao.conectada = true;
  situacao.erro = null;
  log(`escutando o AckRecebido e o PacoteTimeout do cc_ibc (portas ${portaPagamento} e ${portaEmissao})`);
  try {
    await pendentes();
    for await (const evento of iter) {
      try {
        await tratar(evento, portas);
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
