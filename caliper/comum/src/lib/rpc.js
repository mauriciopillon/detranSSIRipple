// Consultas RPC da XRPLEVM; nao publica transacoes assinadas.
function rpcEthereum(config) {
  return async (method, params) => {
    const resposta = await fetch(config.rpcUrl, {
      method: 'POST',
      headers: { 'content-type': 'application/json' },
      body: JSON.stringify({ jsonrpc: '2.0', id: 1, method, params }),
      signal: AbortSignal.timeout(config.rpcTimeoutMs),
    });
    if (!resposta.ok) throw new Error('RPC XRPLEVM indisponivel.');
    const corpo = await resposta.json();
    if (corpo.error || corpo.result === undefined) throw new Error('Resposta RPC XRPLEVM invalida.');
    return corpo.result;
  };
}

module.exports = { rpcEthereum };
