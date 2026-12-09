// Copyright (c) 2026 Rian Carlos Valcanaia - Licensed under MIT License
//
// Escuta dos pacotes do cc_ibc: AckRecebido quando o relayer entrega o ack e
// PacoteTimeout quando o pacote expira sem chegar. O backend acha o pedido pela
// sequencia (PedidoPorSequencia) e, conforme a porta:
//   pagamento (fabric-events): RegistrarPagamentos (em lote); pago, o
//     cc_transferencia ja pede a nova CRLV; timeout ou erro IBC reenviam a
//     mesma VP (o comprador ja autorizou); rejected e reverted ficam para o
//     comprador (front)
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

// Registro do pagamento em lote: no Fabric os envios pelo canal da emissao
// saem um por bloco, e os acks do pagamento que chegam enquanto um lote vai ao
// ledger saem juntos no proximo RegistrarPagamentos (os pedidos de emissao num
// envio so). registrar nao espera o lote: a escuta segue lendo os eventos.
const MAX_LOTE = 64;
const lote = { pendentes: [], ativo: false };

function registrar(pedidoID, origem) {
  if (lote.pendentes.some((item) => item.pedidoID === pedidoID)) return Promise.resolve();
  return new Promise((resolve) => {
    lote.pendentes.push({ pedidoID, origem, resolve });
    if (!lote.ativo) drenarRegistros();
  });
}

async function drenarRegistros() {
  lote.ativo = true;
  try {
    while (lote.pendentes.length > 0) {
      const itens = lote.pendentes.splice(0, MAX_LOTE);
      try {
        const ids = JSON.stringify(itens.map((item) => item.pedidoID));
        const regs = JSON.parse(await submit('cc_transferencia', 'RegistrarPagamentos', ids));
        for (const [i, item] of itens.entries()) await registrado(item.pedidoID, item.origem, regs[i]);
      } catch (err) {
        log(`lote de ${itens.length} pagamento(s): ${err.message}`);
      } finally {
        for (const item of itens) item.resolve();
      }
    }
  } finally {
    lote.ativo = false;
  }
}

// PAGAMENTO_PENDENTE: o ack ainda nao chegou; ESTADO_INVALIDO: ja registrado
async function registrado(pedidoID, origem, reg) {
  if (reg.erro) {
    if (!/PAGAMENTO_PENDENTE|ESTADO_INVALIDO/.test(reg.erro)) log(`${pedidoID}: ${reg.erro}`);
    return;
  }
  situacao.pagamento = { pedidoID, origem, ...reg, em: new Date().toISOString() };
  log(`${pedidoID}: pagamento ${reg.status}${reg.motivo ? ` (${reg.motivo})` : ''} (${origem})`);
  if (reg.status === 'TIMEOUT' || reg.status === 'ERRO_IBC') {
    try {
      await submit('cc_transferencia', 'ReenviarPagamento', pedidoID);
      log(`${pedidoID}: VP do pagamento reenviada`);
    } catch (err) {
      log(`${pedidoID}: ${err.message}`);
    }
  }
}

async function pendentes() {
  const pedidos = await consulta('cc_transferencia', 'ListarPedidos');
  await Promise.all(pedidos.filter((x) => x.estado === 'AGUARDANDO_PAGAMENTO' && x.seqPagamento > 0)
    .map((p) => registrar(p.id, 'pendente')));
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
  const feito = acao(pedidoID, `${evento.eventName} ${canal}/${sequencia}`);
  // o registro do pagamento vai no lote, sem segurar os proximos eventos
  if (tipo !== 'pagamento') await feito;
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
