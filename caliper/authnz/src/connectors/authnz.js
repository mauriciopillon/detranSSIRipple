// Uma TxStatus = AuthN/Z de um pedido: verificacao das provas ja prontas no
// servico (atestados, verificar_ms), SolicitarTransferencia com os atestados
// (o endosso so confere a assinatura do servico) e commit. As
// provas sao o tempo do cliente na carteira: cada worker gera as da rodada antes
// dela (getContext, uma vez por rodada), fora da medicao; pedidos_ms e provas_ms ficam no registro so
// como informacao. Nada revoga durante o authnz, entao as provas seguem atuais;
// se uma ficar desatualizada, e refeita dentro da medicao (registro.reprovas).
// Cada transacao usa um par vendedor/comprador e um veiculo so seus
// (comum/scripts/preparar-pares.sh).
const fs = require('fs');
const path = require('path');
const { randomUUID } = require('crypto');
const { performance } = require('perf_hooks');
const { ConnectorBase, TxStatus, CaliperUtils } = require('@hyperledger/caliper-core');
const { conectarFabric, submeter, motivoErro } = require('../../../comum/src/lib/fabric');
const { servicoCredenciais, provasDoPar, atestadosDoPar, comProvasAtuais } = require('../../../comum/src/lib/credenciais');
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
    // O Caliper chama getContext duas vezes por rodada (prepareTest e
    // executeRound): a primeira gera as provas e a segunda so refaz as que faltaram.
    if (this.rodadaProvas !== roundIndex) {
      this.rodadaProvas = roundIndex;
      this.prontas = new Map();
    }
    await this.gerarProvas(this.config.rodadas[roundIndex].tx / this.config.workers);
    if (!this.fabric) {
      const rede = JSON.parse(fs.readFileSync(path.join(this.workspace, '.runtime', 'fabric.json'), 'utf8'));
      this.fabric = conectarFabric(rede, this.config.timeoutMs);
      this.contrato = this.fabric.contrato('cc_transferencia');
    }
    return {};
  }

  // Provas dos proximos n pares (os desta rodada), antes da medicao. O pedido de
  // prova vale 600 s no servico: por rodada, nao na preparacao. Pula os pares que
  // ja tem provas; as falhas vao para o log so com a causa (sem dados das provas).
  async gerarProvas(n) {
    let falhas = 0;
    let causa;
    for (const par of this.pares.slice(0, n)) {
      if (this.prontas.get(par.indice)?.provas) continue;
      const tempos = {};
      try {
        this.prontas.set(par.indice, { provas: await provasDoPar(this.servico, par, tempos), tempos });
      } catch (erro) {
        this.prontas.set(par.indice, { tempos });
        falhas += 1;
        causa = erro.cause?.code ?? erro.message;
      }
    }
    if (falhas) {
      console.error(`[authnz] worker ${this.workerIndex}, rodada ${this.rodada}: ${falhas} de ${n} pares sem provas (${causa})`);
    }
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
      const pronta = this.prontas?.get(par.indice);
      Object.assign(registro, pronta?.tempos);
      if (!pronta?.provas) throw new Error('provas nao geradas antes da rodada');
      let primeira = true;
      const resultado = await comProvasAtuais(() => {
        fase = 'provas';
        if (primeira) {
          primeira = false;
          return pronta.provas;
        }
        return provasDoPar(this.servico, par, {});
      }, async (provas) => {
        fase = 'verificacao';
        const t1 = performance.now();
        const atestados = await atestadosDoPar(this.servico, provas);
        registro.verificar_ms = performance.now() - t1;
        fase = 'endosso';
        const marcas = {};
        const t2 = performance.now();
        const r = await submeter(this.contrato, 'SolicitarTransferencia', [
          par.placa, 'ANONCREDS', atestados.vendedor, atestados.comprador, this.config.valorVeiculo,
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
