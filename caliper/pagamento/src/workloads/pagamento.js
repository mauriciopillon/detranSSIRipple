// O conector mede uma operacao ate o ACK; consultas de acompanhamento nao
// geram transacoes adicionais nas estatisticas do Caliper.
const { WorkloadModuleBase } = require('@hyperledger/caliper-core');

class Pagamento extends WorkloadModuleBase {
  async submitTransaction() {
    const resultado = await this.sutAdapter.sendRequests({ action: 'pagamento' });
    if (!resultado.IsVerified()) {
      throw new Error('Pagamento sem resultado final conhecido; conta bloqueada, rodada interrompida.');
    }
    return resultado;
  }
}

module.exports.createWorkloadModule = () => new Pagamento();
