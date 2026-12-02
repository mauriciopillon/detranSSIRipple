// Observer de transacoes do Caliper para o Pushgateway da observabilidade
// (monitors.transaction, module ../comum/src/observers/pushgateway.js).
// Diferente do prometheus-push do Caliper: nao zera os contadores no fim da
// rodada (os totais finais batem com o relatorio), agrupa por cenario, execucao
// e worker (uma rodada nao sobrescreve outra) e mede cada etapa pelos campos
// <etapa>_ms que os conectores devolvem no resultado da transacao.
//
// Metricas (rotulos do grupo: cenario, run, worker):
//   detran_caliper_enviadas_total{rodada}
//   detran_caliper_finalizadas_total{rodada, resultado}
//   detran_caliper_latencia_segundos{rodada, etapa}  histograma, so sucessos;
//     etapa "total" e a operacao inteira
const client = require('prom-client');

// mais estreitos de 0,5 a 5 s (AuthN/Z e transacoes Fabric) para o p95 por histograma
const BALDES = [0.05, 0.1, 0.25, 0.5, 0.75, 1, 1.25, 1.5, 2, 2.5, 3, 4, 5, 7.5, 10, 15, 20, 30, 45, 60, 90, 120, 180, 300, 600];

class PushgatewayObserver {
  constructor(opcoes, workerIndex) {
    if (!opcoes?.url) throw new Error('Observer pushgateway precisa de options.url.');
    this.intervaloMs = opcoes.intervaloMs || 2000;
    this.grupo = {
      jobName: 'caliper',
      groupings: { cenario: opcoes.cenario || 'desconhecido', run: opcoes.run || 'desconhecido', worker: String(workerIndex) },
    };
    this.registro = new client.Registry();
    this.enviadas = new client.Counter({
      name: 'detran_caliper_enviadas_total', help: 'Transacoes enviadas pelo Caliper.',
      labelNames: ['rodada'], registers: [this.registro],
    });
    this.finalizadas = new client.Counter({
      name: 'detran_caliper_finalizadas_total', help: 'Transacoes finalizadas, por resultado (success ou erro_<etapa>).',
      labelNames: ['rodada', 'resultado'], registers: [this.registro],
    });
    this.latencia = new client.Histogram({
      name: 'detran_caliper_latencia_segundos', help: 'Latencia das transacoes com sucesso, por etapa (s).',
      labelNames: ['rodada', 'etapa'], buckets: BALDES, registers: [this.registro],
    });
    this.gateway = new client.Pushgateway(opcoes.url, { timeout: 5000 }, this.registro);
    this.avisado = false;
  }

  // PUT do grupo inteiro: o Pushgateway fica com o estado atual do worker.
  enviar() {
    return new Promise((resolver) => {
      this.gateway.push(this.grupo, (erro) => {
        if (erro && !this.avisado) {
          this.avisado = true;
          console.error(`[pushgateway] envio falhou (${erro.message}); a rodada segue sem metricas ao vivo.`);
        }
        resolver();
      });
    });
  }

  async activate(roundIndex, roundLabel) {
    this.rodada = roundLabel || String(roundIndex);
    this.ativo = true;
    // a serie da rodada aparece no Pushgateway antes da primeira transacao
    this.enviadas.labels(this.rodada).inc(0);
    await this.enviar();
    this.timer = setInterval(() => this.enviar(), this.intervaloMs);
  }

  async deactivate() {
    this.ativo = false;
    clearInterval(this.timer);
    await this.enviar();
  }

  txSubmitted(quantidade) {
    if (this.ativo) this.enviadas.labels(this.rodada).inc(quantidade);
  }

  txFinished(resultados) {
    if (!this.ativo) return;
    for (const status of Array.isArray(resultados) ? resultados : [resultados]) {
      const registro = status.GetResult() || {};
      const sucesso = status.GetStatus() === 'success';
      const resultado = typeof registro.resultado === 'string' ? registro.resultado : status.GetStatus();
      this.finalizadas.labels(this.rodada, sucesso ? 'success' : resultado).inc();
      if (!sucesso) continue;
      const total = Number.isFinite(registro.total_ms)
        ? registro.total_ms : status.GetTimeFinal() - status.GetTimeCreate();
      this.latencia.labels(this.rodada, 'total').observe(total / 1000);
      for (const [campo, valor] of Object.entries(registro)) {
        if (campo !== 'total_ms' && campo.endsWith('_ms') && Number.isFinite(valor)) {
          this.latencia.labels(this.rodada, campo.slice(0, -3)).observe(valor / 1000);
        }
      }
    }
  }
}

module.exports.createTxObserver = (opcoes, _messenger, workerIndex) => new PushgatewayObserver(opcoes, workerIndex);
