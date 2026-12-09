// Extensao local do Caliper, sem alteracoes no framework ou nas chains.
// Uma TxStatus corresponde ao envio Fabric ate a observacao do ACK no Fabric.
const fs = require('fs');
const path = require('path');
const { randomUUID } = require('crypto');
const { performance } = require('perf_hooks');
const { setTimeout: esperar } = require('node:timers/promises');
const { ConnectorBase, TxStatus, CaliperUtils } = require('@hyperledger/caliper-core');
const { validarConfig, criarVP, acompanhar } = require('../lib/pagamento');
const { abrirFabric } = require('../lib/fabric');
const { lerContas, marcador, reservar, liberar } = require('../lib/contas');
const { pastaResultados } = require('../../../comum/src/lib/resultados');
const { rpcEthereum } = require('../../../comum/src/lib/rpc');
const { filtrarRegistro, atualizarVazao } = require('../lib/metricas');
const { adquirirEnvio } = require('../../../comum/src/lib/fila-fabric');


class PagamentoConnector extends ConnectorBase {
  // opcoes permite substituir I/O nos testes, sem acessar as chains.
  constructor(workerIndex, opcoes = {}) {
    super(workerIndex, 'pagamento-ibc');
    this.workspace = opcoes.workspace || CaliperUtils.resolvePath('.');
    const parametros = opcoes.parametros || JSON.parse(fs.readFileSync(
      path.join(this.workspace, '.runtime', 'test-params.json'), 'utf8'));
    this.config = { ...parametros.configs };
    this.metrics = parametros.metrics;
    this.vazao = { sucessos: 0, inicio: null, fim: null };
    validarConfig(this.config);
    this.rpc = opcoes.rpc || rpcEthereum(this.config);
    this.now = opcoes.now || (() => performance.now());
    this.esperar = opcoes.esperar || esperar;
    this.fabric = opcoes.fabric;
    this.runId = process.env.CALIPER_RUN_ID || randomUUID();
    if (!/^[a-zA-Z0-9-]+$/.test(this.runId)) throw new Error('CALIPER_RUN_ID invalido.');
    this.pool = opcoes.pool;
    this.ocupado = false;
    this.bloqueado = false;
    this.contador = 0;
  }

  async init() {
    this.pool = this.pool || lerContas(path.join(this.workspace, '.runtime', 'payment-accounts.json'));
    if (Number(BigInt(await this.rpc('eth_chainId', []))) !== this.config.chainId) {
      throw new Error('Chain ID do RPC nao corresponde ao benchmark.');
    }
  }

  async installSmartContract() {} // Nunca faz deploy.

  async prepareWorkerArguments(number) {
    if (!this.pool || this.pool.senders.length < number) throw new Error('Faltam contas exclusivas para os workers.');
    return Array.from({ length: number }, () => ({}));
  }

  async getContext() {
    this.pool = this.pool || lerContas(path.join(this.workspace, '.runtime', 'payment-accounts.json'));
    this.conta = this.pool.senders[this.workerIndex];
    if (!this.conta) throw new Error('Worker sem conta exclusiva.');
    if (fs.existsSync(marcador(this.workspace, this.conta.address))) {
      throw new Error('Conta com pagamento indeterminado; consulte o marcador inflight antes de reutilizar.');
    }
    this.canal = process.env.FABRIC_CHANNEL;
    if (!/^channel-\d+$/.test(this.canal || '')) throw new Error('FABRIC_CHANNEL ausente ou invalido.');
    if (!this.fabric) {
      const rede = JSON.parse(fs.readFileSync(path.join(this.workspace, '.runtime', 'fabric.json'), 'utf8'));
      this.fabric = abrirFabric(rede, this.config.rpcTimeoutMs);
    }
    return {};
  }

  async releaseContext() {
    if (this.fabric) this.fabric.fechar();
    this.fabric = null;
  }

  async _sendSingleRequest(request) {
    if (request.action !== 'pagamento' || this.ocupado || this.bloqueado) {
      throw new Error('Pagamento concorrente ou conta bloqueada: interrompa a rodada.');
    }
    this.ocupado = true;
    const status = new TxStatus();
    const inicioPreparo = this.metrics.preparationLatency ? this.now() : undefined;
    const registro = { chainId: this.config.chainId, run: this.runId, worker: this.workerIndex, operacao: ++this.contador, canal: this.canal };
    let reservado = false;
    let inicioEnvio;
    let inicioFila;
    let envio;
    let fase = 'preparacao';
    try {
      const pagamento = await criarVP(this.conta, this.pool.receiver, this.config,
        `CALIPER:${this.runId}:${this.workerIndex}:${this.contador}`, this.rpc);
      registro.id_pedido = pagamento.vp.payment.id_pedido;
      registro.hash = pagamento.hash;
      registro.sender = pagamento.sender;
      registro.receiver = pagamento.receiver;
      registro.nonce = pagamento.nonce;
      if (this.metrics.preparationLatency) registro.preparacao_ms = this.now() - inicioPreparo;
      status.SetID(registro.id_pedido);

      // Persiste antes de qualquer envio: queda do processo nao libera a conta.
      reservar(this.workspace, registro);
      reservado = true;
      fase = 'fila';
      inicioFila = this.now();
      registro.inicio_fila = Date.now();
      status.SetTimeCreate(registro.inicio_fila);
      envio = await adquirirEnvio(this.workspace, registro, this.config.fabricQueueTimeoutSeconds * 1000);
      if (this.metrics.fabricQueueLatency) registro.fila_fabric_ms = this.now() - inicioFila;
      inicioEnvio = this.now();
      registro.inicio_envio = Date.now();
      status.SetTimeCreate(registro.inicio_envio);
      fase = 'fabric';
      const timeoutNs = ((BigInt(Date.now()) + BigInt(this.config.ibcTimeoutSeconds) * 1000n) * 1000000n).toString();
      await this.fabric.enviar(this.canal, pagamento.vp, timeoutNs, (hash) => {
        registro.fabric_tx = hash;
      });
      envio.liberar();
      envio = null;
      if (this.metrics.fabricCommitLatency) registro.commit_fabric_ms = this.now() - inicioEnvio;
      // horarios absolutos (ms Unix) para casar com os logs dos relayers
      registro.commit_em = Date.now();
      fase = 'ack';
      const final = await acompanhar(pagamento, this.config, {
        now: this.now,
        deadline: inicioEnvio + this.config.ackTimeoutSeconds * 1000,
        esperar: this.esperar,
        consultar: (id, prazo) => this.fabric.consultar(id, prazo),
      });
      registro.resultado = final.status;
      if (this.metrics.ackQueryCount) registro.consultas = final.consultas;
      if (this.metrics.gasUsed) registro.gas_used = final.consulta?.resultado?.gas_used;
      registro.entrega = final.consulta?.estado;
      registro.sequencia = final.consulta?.sequencia;
      if (final.status !== 'prazo_local') {
        liberar(this.workspace, pagamento.sender);
        reservado = false;
        if (this.metrics.ackLatency) {
          registro.ate_ack_ms = this.now() - inicioEnvio;
          registro.ack_em = Date.now();
        }
        status.SetVerification(true);
      } else {
        this.bloqueado = true;
        status.SetVerification(false);
      }
      if (final.status === 'success') status.SetStatusSuccess();
      else status.SetStatusFail();
    } catch (erro) {
      // So libera o envio quando sabemos que nao houve submit ou que o commit
      // foi confirmado (mesmo invalido). Falha indeterminada preserva o lock.
      const semEnvio = fase === 'fila' || (fase === 'fabric' && erro.envioIndeterminado === false);
      if (envio) {
        if (semEnvio) envio.liberar();
        else envio.bloquear();
        envio = null;
      }
      if (semEnvio && reservado) {
        liberar(this.workspace, registro.sender);
        reservado = false;
      }
      if (fase === 'fila' && this.metrics.fabricQueueLatency && inicioFila !== undefined) {
        registro.fila_fabric_ms = this.now() - inicioFila;
      }
      // Nao registra excecoes de SDK/RPC: elas podem incluir a VP assinada.
      registro.resultado = fase === 'preparacao' ? 'erro_preparacao' : `erro_${fase}`;
      this.bloqueado = reservado;
      status.SetStatusFail();
      status.SetVerification(!reservado);
    } finally {
      registro.fim = Date.now();
      if (inicioEnvio !== undefined) registro.observacao_ms = this.now() - inicioEnvio;
      registro.conta_bloqueada = this.bloqueado;
      if (this.metrics.throughput) {
        atualizarVazao(this.vazao, registro);
        fs.writeFileSync(path.join(this.workspace, '.runtime',
          `vazao-${this.runId}-worker-${this.workerIndex}.json`), JSON.stringify(this.vazao), { mode: 0o600 });
      }
      // Nao grava chave privada nem raw_transaction nos resultados.
      fs.appendFileSync(path.join(pastaResultados(this.workspace),
        `pagamento-${this.runId}-worker-${this.workerIndex}.jsonl`), `${JSON.stringify(filtrarRegistro(registro, this.metrics))}\n`, { mode: 0o600 });
      this.ocupado = false;
    }
    status.SetResult(filtrarRegistro(registro, this.metrics));
    return status;
  }
}

module.exports = {
  PagamentoConnector,
  ConnectorFactory: async (workerIndex) => new PagamentoConnector(workerIndex),
};
