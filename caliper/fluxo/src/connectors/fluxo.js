// Uma TxStatus = o fluxo inteiro de um pedido, como pelo front: AuthN/Z
// (provas, verificacao e SolicitarTransferencia), pagamento (VP do comprador,
// EnviarPagamento pelo cc_transferencia e ack da XRPLEVM) e execucao
// (RegistrarPagamento, CRLV emitida e ConcluirTransferencia -> CONCLUIDO).
// O front fica parado: so este conector fecha os pedidos.
const { ConectorPedidos } = require('../../../comum/src/lib/conector');
const { autorizar, pagar, executar } = require('../../../comum/src/lib/etapas');

class FluxoConnector extends ConectorPedidos {
  constructor(workerIndex) {
    super(workerIndex, 'fluxo', 'livre');
  }

  async operacao(par, registro) {
    const pedidoID = await autorizar(this.ctx, par, registro);
    registro.pedido = pedidoID;
    await pagar(this.ctx, par, pedidoID, registro);
    await executar(this.ctx, pedidoID, registro);
  }
}

module.exports = {
  FluxoConnector,
  ConnectorFactory: async (workerIndex) => new FluxoConnector(workerIndex),
};
