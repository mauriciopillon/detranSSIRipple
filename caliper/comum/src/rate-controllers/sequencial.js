// O controle inclui a primeira operacao: nao envia a seguinte antes do ACK.
const { setTimeout: esperar } = require('node:timers/promises');

class Sequencial {
  constructor(stats) { this.stats = stats; }

  async applyRateControl() {
    while (this.stats.getTotalSubmittedTx() > this.stats.getTotalFinishedTx()) {
      await esperar(50);
    }
  }

  async end() {}
}

module.exports.createRateController = (mensagem, stats) => new Sequencial(stats);
