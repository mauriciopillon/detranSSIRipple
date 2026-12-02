// Recupera somente execucoes confirmadas, sem reenviar VP ou publicar por RPC.
const fs = require('fs');
const { getAddress } = require('ethers');
const { marcador } = require('./contas');
const { classificar } = require('./pagamento');

async function recuperarReserva(arquivo, conta, config, deps) {
  if (!fs.existsSync(arquivo)) return { estado: 'livre' };
  let original;
  let registro;
  try {
    original = fs.readFileSync(arquivo, 'utf8');
    registro = JSON.parse(original);
    if (getAddress(registro.sender) !== getAddress(conta.address) ||
        !/^0x[0-9a-fA-F]{64}$/.test(registro.id_pedido || '') ||
        !/^0x[0-9a-fA-F]{64}$/.test(registro.hash || '') ||
        !/^channel-\d+$/.test(registro.canal || '') ||
        !Number.isSafeInteger(registro.nonce) || registro.nonce < 0 ||
        (registro.chainId !== undefined && registro.chainId !== config.chainId)) {
      return { estado: 'bloqueada', motivo: 'marcador_invalido' };
    }
  } catch {
    return { estado: 'bloqueada', motivo: 'marcador_invalido' };
  }
  try {
    const consulta = await deps.consultar(registro.id_pedido, config.rpcTimeoutMs);
    if (consulta.porta !== 'fabric-events' || consulta.canal !== registro.canal) {
      return { estado: 'bloqueada', motivo: 'registro_divergente' };
    }
    const resultado = classificar(consulta, registro.id_pedido, registro.hash);
    // Rejeicao, erro IBC e timeout nao comprovam consumo da assinatura EVM.
    if (!['success', 'reverted'].includes(resultado)) {
      return { estado: 'bloqueada', motivo: resultado || 'pendente' };
    }
    const chainId = BigInt(await deps.rpc('eth_chainId', []));
    const nonce = BigInt(await deps.rpc('eth_getTransactionCount', [registro.sender, 'latest']));
    if (chainId !== BigInt(config.chainId) || nonce <= BigInt(registro.nonce)) {
      return { estado: 'bloqueada', motivo: 'execucao_nao_confirmada' };
    }
    // Nao remove uma reserva que tenha sido substituida durante a consulta.
    if (fs.readFileSync(arquivo, 'utf8') !== original) {
      return { estado: 'bloqueada', motivo: 'marcador_alterado' };
    }
    fs.unlinkSync(arquivo);
    return { estado: 'liberada', motivo: resultado };
  } catch {
    // Mensagens de SDK/RPC podem conter dados assinados; nao as publica.
    return { estado: 'bloqueada', motivo: 'consulta_ou_validacao_falhou' };
  }
}

async function recuperarConta(workspace, conta, config, deps) {
  return recuperarReserva(marcador(workspace, conta.address), conta, config, deps);
}

module.exports = { recuperarConta, recuperarReserva };
