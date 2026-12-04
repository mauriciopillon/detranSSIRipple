// Selecao de saida independente dos dados necessarios para validar o pagamento.
function filtrarRegistro(registro, metricas) {
  const saida = { operacao: registro.operacao, conta_bloqueada: registro.conta_bloqueada };
  const campos = {
    identifiers: ['run', 'worker', 'canal', 'id_pedido', 'hash', 'sender', 'receiver', 'nonce', 'fabric_tx'],
    paymentResults: ['resultado', 'entrega'],
    preparationLatency: ['preparacao_ms'],
    fabricQueueLatency: ['fila_fabric_ms'],
    fabricCommitLatency: ['commit_fabric_ms'],
    ackLatency: ['ate_ack_ms', 'observacao_ms', 'sequencia', 'commit_em', 'ack_em'],
    gasUsed: ['gas_used'],
    ackQueryCount: ['consultas'],
  };
  for (const [seletor, nomes] of Object.entries(campos)) {
    if (metricas[seletor]) for (const nome of nomes) {
      if (registro[nome] !== undefined) saida[nome] = registro[nome];
    }
  }
  return saida;
}

function atualizarVazao(vazao, registro) {
  const inicio = registro.inicio_fila ?? registro.inicio_envio;
  if (!Number.isFinite(inicio)) return;
  vazao.inicio = vazao.inicio === null ? inicio : Math.min(vazao.inicio, inicio);
  vazao.fim = vazao.fim === null ? registro.fim : Math.max(vazao.fim, registro.fim);
  if (registro.resultado === 'success') vazao.sucessos++;
}

module.exports = { filtrarRegistro, atualizarVazao };
