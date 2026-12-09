// Preparacao fora da medicao, com o front parado (a escuta registraria o
// pagamento): cada par livre faz a AuthN/Z (SolicitarTransferencia) e paga o
// pedido (VP da carteira do comprador -> EnviarPagamento); o par vira "pago"
// quando o ack do pagamento chega com success, e o pedido fica em
// AGUARDANDO_PAGAMENTO a espera do RegistrarPagamento da rodada.
// Ate PARALELO pares ao mesmo tempo na AuthN/Z e na VP; o EnviarPagamento fica
// em fila (o pacote do pagamento usa a sequencia do canal no cc_ibc).
//
// Uso (no container, a partir de make/up.sh):
//   pagar-pedidos.js --faltam    confere pagos e pagando; imprime quantos pares livres faltam
//   pagar-pedidos.js             paga os livres que faltam e espera os acks
//   pagar-pedidos.js --conferir  so confere (gancho antes-rodada, ja sob o run.lock)
const fs = require('fs');
const path = require('path');
const { setTimeout: esperar } = require('node:timers/promises');
const { prepararRede } = require('../../comum/scripts/preparar-rede');
const { lerParametros, totalTransacoes } = require('../../comum/src/lib/parametros');
const { lerPares, gravarPares, paresNoEstado, consolidar } = require('../../comum/src/lib/pares');
const { conectarFabric, submeter, avaliar, motivoErro } = require('../../comum/src/lib/fabric');
const { servicoCredenciais, provasDoPar, atestadosDoPar, comProvasAtuais } = require('../../comum/src/lib/credenciais');

const workspace = path.resolve(__dirname, '..');
const modo = process.argv[2] || '--pagar';
const PRAZO_ACKS_MS = 10 * 60 * 1000;
const log = (msg) => console.error(`[pagar-pedidos] ${msg}`);
const contar = (estado, alvo) => paresNoEstado(estado, alvo).length;
const PARALELO = Number(process.env.PREPARAR_PARALELO) > 0 ? Number(process.env.PREPARAR_PARALELO) : 8;

// Um envio de pagamento por vez neste processo.
let filaEnvio = Promise.resolve();
function emFila(tarefa) {
  const resultado = filaEnvio.then(tarefa);
  filaEnvio = resultado.catch(() => {});
  return resultado;
}

// Situacao de um par com pedido: pago (ack success), pagando (ack pendente) ou
// usado (pedido fora de AGUARDANDO_PAGAMENTO, sem pagamento ou nao pago).
// Pedido inexistente tambem e usado: o pares.json fica no clone entre redes e
// pode guardar pedidos de uma rede anterior (preparacao interrompida).
async function situacao(transferencia, ibc, pedidoID) {
  let pedido;
  try {
    pedido = await avaliar(transferencia, 'ConsultarPedido', [pedidoID]);
  } catch (erro) {
    if (motivoErro(erro) === 'PEDIDO_NAO_ENCONTRADO') return 'usado';
    throw erro;
  }
  if (pedido.estado !== 'AGUARDANDO_PAGAMENTO' || !pedido.seqPagamento) return 'usado';
  const pagamento = await avaliar(ibc, 'ConsultarPagamento', [pedido.idPagamento]);
  if (pagamento.estado === 'PENDENTE') return 'pagando';
  return pagamento.estado === 'ACK' && pagamento.resultado?.status === 'success' ? 'pago' : 'usado';
}

async function conferir(estado, transferencia, ibc) {
  for (const par of estado.pares.filter((p) => p.estado === 'pago' || p.estado === 'pagando')) {
    par.estado = par.pedido ? await situacao(transferencia, ibc, par.pedido) : 'usado';
  }
  gravarPares(workspace, estado);
}

async function pagar(par, estado, config, servico, transferencia) {
  par.estado = 'pagando';
  gravarPares(workspace, estado);
  try {
    const pedidoID = Buffer.from(await comProvasAtuais(
      () => provasDoPar(servico, par),
      async (provas) => {
        const atestados = await atestadosDoPar(servico, provas);
        return submeter(transferencia, 'SolicitarTransferencia', [
          par.placa, 'ANONCREDS', atestados.vendedor, atestados.comprador, config.valorVeiculo,
        ]);
      },
    )).toString('utf8');
    par.pedido = pedidoID;
    gravarPares(workspace, estado);
    const pedido = await avaliar(transferencia, 'ConsultarPedido', [pedidoID]);
    const { vp } = await servico.pagar(par.comprador.nome, pedido.idPagamento, pedido.contaXRPLOrigem, pedido.valorVeiculo);
    // A mesma VP de novo se o envio falhar (ex.: MVCC com o relayer); o nonce nao muda.
    await emFila(async () => {
      for (let tentativa = 1; ; tentativa += 1) {
        try {
          await submeter(transferencia, 'EnviarPagamento', [pedidoID, JSON.stringify(vp)]);
          return;
        } catch (erro) {
          if (tentativa === 3) throw erro;
          log(`${par.placa}: EnviarPagamento ${motivoErro(erro)}, tentando de novo`);
          await esperar(1000);
        }
      }
    });
  } catch (erro) {
    log(`${par.placa}: ${motivoErro(erro)}`);
    // Sem pedido nada foi aberto; com pedido, a conferencia decide.
    if (!par.pedido) par.estado = 'usado';
    gravarPares(workspace, estado);
  }
}

async function principal() {
  const config = lerParametros(workspace).configs;
  const total = totalTransacoes(config);
  // Primeira preparacao: o estado vazio e o mesmo que o preparar-pares.sh cria.
  if (modo !== '--conferir' && !fs.existsSync(path.join(workspace, '.runtime', 'pares.json'))) {
    gravarPares(workspace, { versao: 1, pares: [] });
  }
  consolidar(workspace);
  const projeto = path.resolve(process.env.PROJETO || path.join(workspace, '..', '..'));
  const rede = JSON.parse(fs.readFileSync(prepararRede(projeto, workspace), 'utf8'));
  const fabric = conectarFabric(rede, config.timeoutMs);
  try {
    const transferencia = fabric.contrato('cc_transferencia');
    const ibc = fabric.contrato('cc_ibc');
    const estado = lerPares(workspace);
    await conferir(estado, transferencia, ibc);
    const prontos = () => contar(estado, 'pago') + contar(estado, 'pagando');
    if (modo === '--faltam') {
      console.log(Math.max(0, total - prontos()));
      return;
    }
    if (modo === '--pagar') {
      const servico = servicoCredenciais(config.servicoUrl, config.timeoutMs);
      if ((await servico.saude()).ok !== true) throw new Error('Servico de credenciais fora do ar.');
      const livres = paresNoEstado(estado, 'livre').slice(0, Math.max(0, total - prontos()));
      log(`pagando ${livres.length} pedidos (${contar(estado, 'pago')} ja pagos)`);
      let proximo = 0;
      let enviados = 0;
      const trabalhador = async () => {
        while (proximo < livres.length) {
          const par = livres[proximo];
          proximo += 1;
          await pagar(par, estado, config, servico, transferencia);
          enviados += 1;
          if (enviados % 10 === 0) log(`${enviados}/${livres.length} enviados`);
        }
      };
      await Promise.all(Array.from({ length: Math.min(PARALELO, livres.length) }, trabalhador));
      const limite = Date.now() + PRAZO_ACKS_MS;
      while (contar(estado, 'pagando') && Date.now() < limite) {
        await esperar(2000);
        await conferir(estado, transferencia, ibc);
      }
    }
    const pagos = contar(estado, 'pago');
    log(`${pagos} pedidos pagos para ${total} transacoes (${contar(estado, 'pagando')} aguardando ack, ` +
      `${contar(estado, 'livre')} pares livres)`);
    if (pagos < total) process.exitCode = 1;
  } finally {
    fabric.fechar();
  }
}

if (!['--faltam', '--pagar', '--conferir'].includes(modo)) {
  log('Use --faltam, --conferir ou nenhum argumento.');
  process.exit(1);
}
// --conferir roda no gancho, ja sob o run.lock do entrypoint.
const lock = path.join(workspace, '.runtime', 'run.lock');
if (modo !== '--conferir') {
  try {
    fs.mkdirSync(lock);
  } catch {
    log('Preparacao bloqueada: run.lock existe; confira execucoes ativas.');
    process.exit(1);
  }
}
principal().catch((erro) => {
  log(`falhou: ${erro.message}`);
  process.exitCode = 1;
}).finally(() => {
  if (modo !== '--conferir') fs.rmdirSync(lock);
});
