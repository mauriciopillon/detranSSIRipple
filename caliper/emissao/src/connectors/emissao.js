// Uma TxStatus = execucao de um pedido ja pago na preparacao, como a escuta do
// front faria: RegistrarPagamento (envia o pacote de emissao) -> DetranEmissor e
// oraculo na indy_besu -> ack no Fabric (CRLV emitida) -> ConcluirTransferencia
// (CONCLUIDO). O front fica parado: so este conector fecha os pedidos.
const { ConectorPedidos } = require('../../../comum/src/lib/conector');
const { executar } = require('../../../comum/src/lib/etapas');

class EmissaoConnector extends ConectorPedidos {
  constructor(workerIndex) {
    super(workerIndex, 'emissao', 'pago');
  }

  async operacao(par, registro) {
    registro.pedido = par.pedido;
    await executar(this.ctx, par.pedido, registro);
  }
}

module.exports = {
  EmissaoConnector,
  ConnectorFactory: async (workerIndex) => new EmissaoConnector(workerIndex),
};
