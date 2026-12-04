// Conector dos cenarios de pedido (emissao, fluxo): uma TxStatus = um par
// preparado (comum/scripts/preparar-pares.sh) levado pelas etapas do cenario.
// A subclasse define estadoPares e operacao(par, registro).
const fs = require('fs');
const path = require('path');
const { randomUUID } = require('crypto');
const { performance } = require('perf_hooks');
const { ConnectorBase, TxStatus, CaliperUtils } = require('@hyperledger/caliper-core');
const { motivoErro } = require('./fabric');
const { abrirContexto } = require('./etapas');
const { paresDoWorker, registrarUso } = require('./pares');
const { pastaResultados } = require('./resultados');

// Codigo do motivo: o da etapa, o do servico de credenciais (sem a resposta,
// que pode conter dados das credenciais) ou o do Fabric.
function motivo(erro) {
  if (erro.codigo) return erro.codigo;
  if (erro.fase?.startsWith('fila_')) return 'FILA';
  if (['provas', 'vp'].includes(erro.fase)) return 'SERVICO';
  return motivoErro(erro);
}

class ConectorPedidos extends ConnectorBase {
  constructor(workerIndex, nome, estadoPares) {
    super(workerIndex, nome);
    this.nome = nome;
    this.estadoPares = estadoPares;
    this.workspace = CaliperUtils.resolvePath('.');
    const parametros = JSON.parse(fs.readFileSync(path.join(this.workspace, '.runtime', 'test-params.json'), 'utf8'));
    this.config = parametros.configs;
    this.runId = process.env.CALIPER_RUN_ID || randomUUID();
    if (!/^[a-zA-Z0-9-]+$/.test(this.runId)) throw new Error('CALIPER_RUN_ID invalido.');
    this.contador = 0;
  }

  async init() {}

  async installSmartContract() {} // Nunca faz deploy.

  async prepareWorkerArguments(number) {
    return Array.from({ length: number }, () => ({}));
  }

  async getContext(roundIndex) {
    this.rodada = roundIndex;
    if (!this.pares) {
      this.pares = paresDoWorker(this.workspace, this.workerIndex, this.config.workers, this.estadoPares);
    }
    if (!this.ctx) {
      this.ctx = await abrirContexto(this.workspace, this.config);
      Object.assign(this.ctx, { workspace: this.workspace, runId: this.runId, worker: this.workerIndex, config: this.config });
    }
    return {};
  }

  async releaseContext() {
    if (this.ctx) this.ctx.fechar();
    this.ctx = null;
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
    try {
      await this.operacao(par, registro);
      registro.resultado = 'success';
      status.SetStatusSuccess();
    } catch (erro) {
      registro.resultado = `erro_${erro.fase || 'operacao'}`;
      registro.motivo = motivo(erro);
      status.SetStatusFail();
    }
    registro.total_ms = performance.now() - inicio;
    // tempo do sistema: sem as provas e a assinatura da VP (tempo do cliente na carteira)
    const carteira = (registro.provas_ms || 0) + (registro.vp_ms || 0);
    if (carteira) registro.sistema_ms = registro.total_ms - carteira;
    return this.finalizar(status, registro);
  }

  finalizar(status, registro) {
    registro.fim = Date.now();
    fs.appendFileSync(path.join(pastaResultados(this.workspace),
      `${this.nome}-${this.runId}-worker-${this.workerIndex}.jsonl`), `${JSON.stringify(registro)}\n`, { mode: 0o600 });
    status.SetVerification(true);
    status.SetResult(registro);
    return status;
  }
}

module.exports = { ConectorPedidos };
