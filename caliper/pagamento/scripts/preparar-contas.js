// Gera contas exclusivas do benchmark, sem registrar DIDs ou financiar por RPC.
const fs = require('fs');
const path = require('path');
const { randomUUID } = require('crypto');
const { Wallet, getAddress } = require('ethers');
const { lerContas } = require('../src/lib/contas');
const { lerParametros } = require('../src/lib/parametros');

function prepararContas(workspace, projeto, quantidade = 1, receiver) {
  if (!Number.isSafeInteger(quantidade) || quantidade < 1 || quantidade > 100) {
    throw new Error('accounts deve estar entre 1 e 100.');
  }
  const runtime = path.join(workspace, '.runtime');
  fs.mkdirSync(runtime, { recursive: true });
  const lock = path.join(runtime, 'run.lock');
  try {
    fs.mkdirSync(lock);
  } catch (erro) {
    if (erro.code === 'EEXIST') throw new Error('Preparacao bloqueada: run.lock existe; confira execucoes ativas.');
    throw erro;
  }
  const arquivo = path.join(runtime, 'payment-accounts.json');
  const temporario = path.join(runtime, `.payment-accounts-${randomUUID()}.tmp`);
  try {
    if (!receiver) {
      const contas = JSON.parse(fs.readFileSync(path.join(projeto, 'src_codes',
        'xrplevm-module', 'config', 'user-accounts.json'), 'utf8')).accounts;
      const bob = contas.find((conta) => conta.name === 'bob');
      if (!bob) throw new Error('Informe receiver em test-params.json ou configure Bob no modulo XRPLEVM.');
      receiver = bob.evm_address;
    }
    receiver = getAddress(receiver);
    const pool = fs.existsSync(arquivo) ? lerContas(arquivo) : { receiver, senders: [] };
    if (pool.receiver !== receiver) {
      throw new Error('Destinatario difere do pool existente; as contas nao foram alteradas.');
    }
    // Diminuir accounts nao apaga contas nem troca a ordem usada pelos workers.
    if (pool.senders.length >= quantidade) return pool;
    const enderecos = new Set(pool.senders.map((conta) => conta.address.toLowerCase()));
    enderecos.add(receiver.toLowerCase());
    while (pool.senders.length < quantidade) {
      const carteira = Wallet.createRandom();
      if (enderecos.has(carteira.address.toLowerCase())) continue;
      enderecos.add(carteira.address.toLowerCase());
      pool.senders.push({ address: carteira.address, privateKey: carteira.privateKey });
    }
    // Substituicao atomica: falha antes do rename preserva o pool anterior.
    fs.writeFileSync(temporario, `${JSON.stringify(pool, null, 2)}\n`, { flag: 'wx', mode: 0o600 });
    fs.renameSync(temporario, arquivo);
    return pool;
  } finally {
    if (fs.existsSync(temporario)) fs.unlinkSync(temporario);
    fs.rmdirSync(lock);
  }
}

if (require.main === module) {
  try {
    const workspace = path.resolve(__dirname, '..');
    const parametros = lerParametros(workspace).configs;
    const pool = prepararContas(workspace, process.env.PROJETO || path.resolve(workspace, '../..'),
      parametros.accounts, parametros.receiver);
    console.log(`Pool pronto: ${pool.senders.length} conta(s); destinatario ${pool.receiver}.`);
    console.log('Financiando as contas do benchmark. Chaves em .runtime/');
  } catch (erro) {
    console.error(`Nao foi possivel preparar contas: ${erro.message}`);
    process.exitCode = 1;
  }
}

module.exports = { prepararContas };
