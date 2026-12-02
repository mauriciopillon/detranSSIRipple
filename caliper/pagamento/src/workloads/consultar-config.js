// Consulta somente leitura para validar o gateway e a identidade svc-detran.
const { WorkloadModuleBase } = require('@hyperledger/caliper-core');

class ConsultarConfig extends WorkloadModuleBase {
  async submitTransaction() {
    return this.sutAdapter.sendRequests({
      contractId: 'cc_transferencia',
      contractFunction: 'ConsultarConfig',
      contractArguments: [],
      invokerIdentity: 'svc-detran',
      readOnly: true,
    });
  }
}

module.exports.createWorkloadModule = () => new ConsultarConfig();
