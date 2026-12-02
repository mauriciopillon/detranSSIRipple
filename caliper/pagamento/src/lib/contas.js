const fs = require('fs');
const path = require('path');
const { Wallet, getAddress } = require('ethers');

function lerContas(arquivo) {
  const pool = JSON.parse(fs.readFileSync(arquivo, 'utf8'));
  pool.receiver = getAddress(pool.receiver);
  if (!Array.isArray(pool.senders) || pool.senders.length === 0) throw new Error('Pool sem contas.');
  const enderecos = new Set();
  for (const conta of pool.senders) {
    const endereco = new Wallet(conta.privateKey).address;
    if (endereco !== getAddress(conta.address) || endereco === pool.receiver || enderecos.has(endereco)) {
      throw new Error('Contas duplicadas, inconsistentes ou iguais ao destinatario.');
    }
    enderecos.add(endereco);
  }
  return pool;
}

function marcador(workspace, endereco) {
  return path.join(workspace, '.runtime', `inflight-${endereco.toLowerCase()}.json`);
}

function reservar(workspace, registro) {
  fs.writeFileSync(marcador(workspace, registro.sender), `${JSON.stringify(registro)}\n`, {
    flag: 'wx', mode: 0o600,
  });
}

function liberar(workspace, endereco) {
  fs.unlinkSync(marcador(workspace, endereco));
}

module.exports = { lerContas, marcador, reservar, liberar };
