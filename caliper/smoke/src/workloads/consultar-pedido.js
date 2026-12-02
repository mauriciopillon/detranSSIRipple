// Reutiliza um pedido existente. A preparacao nao faz parte da medicao.
const { WorkloadModuleBase } = require('@hyperledger/caliper-core');

class ConsultarPedido extends WorkloadModuleBase {
  async initializeWorkloadModule(...args) {
    await super.initializeWorkloadModule(...args);
    this.pedido = (process.env.PEDIDO_ID || '').trim();
    if (!this.pedido) {
      throw new Error('Informe PEDIDO_ID de um pedido existente no Fabric.');
    }
  }

  async submitTransaction() {
    return this.sutAdapter.sendRequests({
      contractId: 'cc_transferencia',
      contractFunction: 'ConsultarPedido',
      contractArguments: [this.pedido],
      invokerIdentity: 'svc-detran',
      readOnly: true,
    });
  }
}

module.exports.createWorkloadModule = () => new ConsultarPedido();
