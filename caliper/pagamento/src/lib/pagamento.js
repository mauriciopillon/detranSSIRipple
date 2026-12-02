// Mesmo envelope do create_vp.py: id_pedido = keccak256(texto), data = UTF-8.
// A assinatura e local. Nao usa eth_sendRawTransaction no fluxo medido.
const { Wallet, keccak256, toUtf8Bytes, hexlify, parseEther } = require('ethers');

function validarConfig(config) {
  if (!Number.isSafeInteger(config.chainId) || config.chainId <= 0) throw new Error('chainId invalido.');
  if (parseEther(config.amountXrp) <= 0n) throw new Error('amountXrp deve ser positivo.');
  for (const campo of ['gasLimit', 'ibcTimeoutSeconds', 'ackTimeoutSeconds', 'fabricQueueTimeoutSeconds', 'pollIntervalMs', 'rpcTimeoutMs']) {
    if (!Number.isSafeInteger(config[campo]) || config[campo] <= 0) throw new Error(`${campo} invalido.`);
  }
  if (config.gasLimit > 1000000) throw new Error('gasLimit excede o limite atual do fabric-events.');
  if (config.ibcTimeoutSeconds <= config.ackTimeoutSeconds) {
    throw new Error('O timeout IBC deve superar o prazo local de espera pelo ACK.');
  }
  if (!['http:', 'https:'].includes(new URL(config.rpcUrl).protocol)) throw new Error('RPC invalido.');
  return config;
}

async function criarVP(conta, receiver, config, idTexto, rpc) {
  const carteira = new Wallet(conta.privateKey);
  const [nonceHex, gasPriceHex] = await Promise.all([
    rpc('eth_getTransactionCount', [carteira.address, 'pending']),
    rpc('eth_gasPrice', []),
  ]);
  const nonce = Number(BigInt(nonceHex));
  if (!Number.isSafeInteger(nonce) || nonce < 0) throw new Error('Nonce fora do intervalo suportado.');
  const dados = toUtf8Bytes(idTexto);
  const id = keccak256(dados);
  const gasIntrinseco = 21000 + [...dados].reduce((soma, byte) => soma + (byte === 0 ? 4 : 16), 0);
  if (config.gasLimit < gasIntrinseco) throw new Error('Gas insuficiente para o data do teste.');
  const raw = await carteira.signTransaction({
    type: 0,
    chainId: config.chainId,
    nonce,
    to: receiver,
    value: parseEther(config.amountXrp),
    gasLimit: config.gasLimit,
    gasPrice: BigInt(gasPriceHex),
    data: hexlify(dados),
  });
  return {
    vp: {
      '@context': ['https://www.w3.org/ns/credentials/v2'],
      type: ['VerifiablePresentation'],
      payment: { id_pedido: id, raw_transaction: raw },
    },
    hash: keccak256(raw),
    nonce,
    sender: carteira.address,
    receiver,
  };
}

function classificar(consulta, id, hash) {
  if (consulta.id_pedido !== id) throw new Error('ID do ACK divergente.');
  if (consulta.estado === 'PENDENTE') return null;
  if (consulta.estado === 'TIMEOUT') return 'timeout_ibc';
  if (consulta.estado !== 'ACK') throw new Error('Estado IBC desconhecido.');
  if (consulta.erro_ibc) return 'erro_ibc';
  const resultado = consulta.resultado;
  if (!resultado || resultado.id_pedido !== id || !['success', 'rejected', 'reverted'].includes(resultado.status)) {
    throw new Error('Resultado EVM ausente ou invalido.');
  }
  if ((resultado.status !== 'rejected' || resultado.hash) && resultado.hash?.toLowerCase() !== hash.toLowerCase()) {
    throw new Error('Hash do ACK nao corresponde a transacao assinada.');
  }
  return resultado.status;
}

// Dependencias injetaveis para testar sem RPC, Fabric ou passagem de tempo real.
async function acompanhar(pagamento, config, deps) {
  const inicio = deps.now();
  const deadline = deps.deadline ?? (inicio + config.ackTimeoutSeconds * 1000);
  let consultas = 0;
  while (deps.now() < deadline) {
    let resposta;
    try {
      resposta = await deps.consultar(pagamento.vp.payment.id_pedido, deadline - deps.now());
    } catch {
      // Uma indisponibilidade temporaria nao e um resultado final do pagamento.
    }
    consultas++;
    if (resposta) {
      const status = classificar(resposta, pagamento.vp.payment.id_pedido, pagamento.hash);
      if (status) return { status, consulta: resposta, consultas };
    }
    await deps.esperar(Math.min(config.pollIntervalMs, Math.max(0, deadline - deps.now())));
  }
  return { status: 'prazo_local', consultas };
}

module.exports = { validarConfig, criarVP, classificar, acompanhar };
