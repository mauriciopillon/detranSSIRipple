// A operacao medida inteira fica no conector do cenario (authnz, emissao).
const { WorkloadModuleBase } = require('@hyperledger/caliper-core');

class Operacao extends WorkloadModuleBase {
  async submitTransaction() {
    return this.sutAdapter.sendRequests({});
  }
}

module.exports.createWorkloadModule = () => new Operacao();
