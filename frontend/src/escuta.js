// Copyright (c) 2026 Rian Carlos Valcanaia - Licensed under MIT License
//
// Escuta do ack da emissao da nova CRLV: o cc_ibc emite AckRecebido quando o
// relayer entrega o ack do DetranEmissor; o backend acha o pedido pela
// sequencia (PedidoPorSequencia) e chama o ConcluirTransferencia.
//
// A cada conexao conclui tambem os pedidos que ja estavam em AGUARDANDO_CRLV,
// para nao perder um ack entregue com o front fora do ar. Sem rede, tenta de
// novo depois de INTERVALO_MS.

const { submit, consulta, eventos, reiniciar } = require('./fabric');

const INTERVALO_MS = 5000;
const situacao = { conectada: false, ultimo: null, erro: null };

const log = (msg) => console.log(`[escuta] ${msg}`);

// ACK_INDISPONIVEL: o ack ainda nao chegou; o evento conclui depois
async function concluir(pedidoID, origem) {
  try {
    await submit('cc_transferencia', 'ConcluirTransferencia', pedidoID);
    situacao.ultimo = { pedidoID, origem, em: new Date().toISOString() };
    log(`${pedidoID} concluido (${origem})`);
  } catch (err) {
    if (!err.message.includes('ACK_INDISPONIVEL')) log(`${pedidoID}: ${err.message}`);
  }
}

async function pendentes() {
  const pedidos = await consulta('cc_transferencia', 'ListarPedidos');
  for (const p of pedidos.filter((x) => x.estado === 'AGUARDANDO_CRLV')) {
    await concluir(p.id, 'pendente');
  }
}

async function tratar(evento, portaEmissao) {
  if (evento.eventName !== 'AckRecebido') return;
  const { porta, canal, sequencia } = JSON.parse(new TextDecoder().decode(evento.payload));
  if (porta !== portaEmissao) return;
  const pedidoID = await consulta('cc_transferencia', 'PedidoPorSequencia', canal, String(sequencia));
  await concluir(pedidoID, `AckRecebido ${canal}/${sequencia}`);
}

async function escutar() {
  const { portaEmissao } = await consulta('cc_transferencia', 'ConsultarConfig');
  const iter = await eventos('cc_ibc');
  situacao.conectada = true;
  situacao.erro = null;
  log(`escutando o AckRecebido do cc_ibc (porta ${portaEmissao})`);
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
