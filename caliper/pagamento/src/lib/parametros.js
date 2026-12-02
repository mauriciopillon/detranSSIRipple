const fs = require('fs');
const path = require('path');
const { getAddress, parseEther } = require('ethers');
const { validarConfig } = require('./pagamento');

function lerParametros(workspace) {
  const parametros = JSON.parse(fs.readFileSync(path.join(workspace, 'test-params.json'), 'utf8'));
  const config = parametros.configs;
  if (!config || typeof config !== 'object') throw new Error('configs ausente ou invalido.');
  // na baia a XRPLEVM esta em outra maquina (caliper/Makefile, HOST_XRPLEVM)
  if (process.env.CALIPER_XRPLEVM_RPC) config.rpcUrl = process.env.CALIPER_XRPLEVM_RPC;
  validarConfig(config);
  for (const campo of ['txNumber', 'workers', 'accounts']) {
    if (!Number.isSafeInteger(config[campo]) || config[campo] < 1) {
      throw new Error(`${campo} deve ser um inteiro positivo.`);
    }
  }
  if (config.accounts > 100 || config.accounts < config.workers) {
    throw new Error('accounts deve ser no maximo 100 e fornecer uma conta por worker.');
  }
  if (config.txNumber < config.workers) {
    throw new Error('txNumber deve ser maior ou igual a workers.');
  }
  if (typeof config.initialBalanceXrp !== 'string' || parseEther(config.initialBalanceXrp) < 0n) {
    throw new Error('initialBalanceXrp deve ser uma string com saldo nao negativo.');
  }
  if (config.receiver !== null) config.receiver = getAddress(config.receiver);
  const metricas = parametros.metrics;
  for (const campo of ['preparationLatency', 'fabricQueueLatency', 'fabricCommitLatency', 'ackLatency', 'throughput',
    'paymentResults', 'gasUsed', 'ackQueryCount', 'identifiers', 'mean', 'median', 'p95', 'p99']) {
    if (!metricas || typeof metricas[campo] !== 'boolean') throw new Error(`metrics.${campo} deve ser booleano.`);
  }
  const recursos = metricas.resources;
  if (!recursos || typeof recursos.cpu !== 'boolean' || typeof recursos.memory !== 'boolean' ||
      !Number.isFinite(recursos.intervalSeconds) || recursos.intervalSeconds < 1 ||
      !Array.isArray(recursos.containers) || recursos.containers.some((nome) =>
        typeof nome !== 'string' || !/^[a-zA-Z0-9][a-zA-Z0-9_.-]*$/.test(nome))) {
    throw new Error('metrics.resources invalido: informe cpu, memory, intervalSeconds >= 1 e containers como lista de nomes/IDs.');
  }
  return parametros;
}

module.exports = { lerParametros };
