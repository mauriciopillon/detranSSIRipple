// Uma TxStatus = AuthN/Z de um pedido, como no front: pedido de prova e prova
// das carteiras do vendedor e do comprador, SolicitarTransferencia (endosso com
// a verificacao das provas pelo servico) e commit. Cada transacao usa um par
// vendedor/comprador e um veiculo so seus (comum/scripts/preparar-pares.sh).
const fs = require('fs');
const path = require('path');
const { randomUUID } = require('crypto');
const { performance } = require('perf_hooks');
const { ConnectorBase, TxStatus, CaliperUtils } = require('@hyperledger/caliper-core');
const { conectarFabric, submeter, motivoErro } = require('../../../comum/src/lib/fabric');
const { servicoCredenciais, provasDoPar, comProvasAtuais } = require('../../../comum/src/lib/credenciais');
const { paresDoWorker, registrarUso } = require('../../../comum/src/lib/pares');
const { pastaResultados } = require('../../../comum/src/lib/resultados');

class AuthnzConnector extends ConnectorBase {
  constructor(workerIndex) {
    super(workerIndex, 'authnz');
    this.workspace = CaliperUtils.resolvePath('.');
    const parametros = JSON.parse(fs.readFileSync(path.join(this.workspace, '.runtime', 'test-params.json'), 'utf8'));
    this.config = parametros.configs;
    this.runId = process.env.CALIPER_RUN_ID || randomUUID();
    if (!/^[a-zA-Z0-9-]+$/.test(this.runId)) throw new Error('CALIPER_RUN_ID invalido.');
    this.servico = servicoCredenciais(this.config.servicoUrl, this.config.timeoutMs);
    this.contador = 0;
  }

  async init() {
    if ((await this.servico.saude()).ok !== true) throw new Error('Servico de credenciais fora do ar.');
  }

  async installSmartContract() {} // Nunca faz deploy.

  async prepareWorkerArguments(number) {
    return Array.from({ length: number }, () => ({}));
  }

  async getContext(roundIndex) {
    this.rodada = roundIndex;
    if (!this.pares) {
      this.pares = paresDoWorker(this.workspace, this.workerIndex, this.config.workers);
    }
    if (!this.fabric) {
      const rede = JSON.parse(fs.readFileSync(path.join(this.workspace, '.runtime', 'fabric.json'), 'utf8'));
      this.fabric = conectarFabric(rede, this.config.timeoutMs);
      this.contrato = this.fabric.contrato('cc_transferencia');
    }
    return {};
  }

  async releaseContext() {
    if (this.fabric) this.fabric.fechar();
    this.fabric = null;
  }

  async _sendSingleRequest() {
    const status = new TxStatus();
    const par = this.pares.shift();
    const registro = { run: this.runId, worker: this.workerIndex, rodada: this.rodada, operacao: ++this.contador };
    if (!par) {
      registro.resultado = 'sem_par';
      status.SetStatusFail();
      return this.finalizar(status, registro);
    }
    // Registra antes do uso: um par tentado nunca volta para outra rodada.
    registrarUso(this.workspace, par);
    registro.placa = par.placa;
    status.SetID(par.placa);
    const inicio = performance.now();
    registro.inicio = Date.now();
    let fase = 'provas';
    try {
      const resultado = await comProvasAtuais(() => {
        fase = 'provas';
        return provasDoPar(this.servico, par, registro);
      }, async (provas) => {
        fase = 'endosso';
        const marcas = {};
        const t2 = performance.now();
        const r = await submeter(this.contrato, 'SolicitarTransferencia', [
          par.placa, 'ANONCREDS', provas.vendedor, provas.comprador, this.config.valorVeiculo,
        ], (tx) => { registro.fabric_tx = tx; }, marcas);
        registro.endosso_ms = marcas.endossado - t2;
        registro.commit_ms = performance.now() - marcas.endossado;
        return r;
      }, registro);
      registro.pedido = Buffer.from(resultado).toString('utf8');
      registro.resultado = 'success';
      status.SetStatusSuccess();
    } catch (erro) {
      if (fase === 'endosso' && erro.envioIndeterminado !== undefined) {
        fase = erro.envioIndeterminado || erro.codigoValidacao !== undefined ? 'commit' : 'endosso';
      }
      registro.resultado = `erro_${fase}`;
      registro.motivo = fase === 'provas' ? 'SERVICO' : motivoErro(erro);
      status.SetStatusFail();
    }
    registro.total_ms = performance.now() - inicio;
    return this.finalizar(status, registro);
  }

  finalizar(status, registro) {
    registro.fim = Date.now();
    fs.appendFileSync(path.join(pastaResultados(this.workspace),
      `authnz-${this.runId}-worker-${this.workerIndex}.jsonl`), `${JSON.stringify(registro)}\n`, { mode: 0o600 });
    status.SetVerification(true);
    status.SetResult(registro);
    return status;
  }
}

module.exports = {
  AuthnzConnector,
  ConnectorFactory: async (workerIndex) => new AuthnzConnector(workerIndex),
};
