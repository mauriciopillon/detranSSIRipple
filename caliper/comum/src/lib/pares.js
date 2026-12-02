// Pares da preparacao (comum/scripts/preparar-pares.sh) dentro do container.
// Estados: livre (pronto para a AuthN/Z), pagando e pago (pedido aberto e pago
// na preparacao da emissao) e usado. O conector registra cada par antes de
// usa-lo em .runtime/usados.jsonl; a marcacao em pares.json acontece fora da
// medicao, antes e depois da rodada.
const fs = require('fs');
const path = require('path');

const arquivoPares = (workspace) => path.join(workspace, '.runtime', 'pares.json');
const arquivoUsados = (workspace) => path.join(workspace, '.runtime', 'usados.jsonl');

function lerPares(workspace) {
  const estado = JSON.parse(fs.readFileSync(arquivoPares(workspace), 'utf8'));
  if (estado.versao !== 1 || !Array.isArray(estado.pares)) throw new Error('pares.json invalido.');
  return estado;
}

function gravarPares(workspace, estado) {
  const temporario = `${arquivoPares(workspace)}.tmp`;
  fs.writeFileSync(temporario, `${JSON.stringify(estado)}\n`, { mode: 0o600 });
  fs.renameSync(temporario, arquivoPares(workspace));
}

// Pares conferidos (com DIDs) no estado pedido, na ordem da preparacao (indice).
const paresNoEstado = (estado, alvo) => estado.pares
  .filter((par) => par.estado === alvo && par.vendedor.did && par.comprador.did)
  .sort((a, b) => a.indice - b.indice);

// Pares do worker: posicoes w, w+W, w+2W... da lista no estado pedido.
function paresDoWorker(workspace, worker, workers, alvo = 'livre') {
  return paresNoEstado(lerPares(workspace), alvo).filter((_, posicao) => posicao % workers === worker);
}

function registrarUso(workspace, par) {
  fs.appendFileSync(arquivoUsados(workspace), `${JSON.stringify({ indice: par.indice })}\n`, { mode: 0o600 });
}

// Passa os usados para pares.json e devolve quantos restam no estado pedido.
function consolidar(workspace, alvo = 'livre') {
  const estado = lerPares(workspace);
  const usados = fs.existsSync(arquivoUsados(workspace))
    ? new Set(fs.readFileSync(arquivoUsados(workspace), 'utf8').trim().split('\n').filter(Boolean)
      .map((linha) => JSON.parse(linha).indice))
    : new Set();
  for (const par of estado.pares) if (usados.has(par.indice)) par.estado = 'usado';
  gravarPares(workspace, estado);
  if (usados.size) fs.unlinkSync(arquivoUsados(workspace));
  return paresNoEstado(estado, alvo).length;
}

module.exports = { lerPares, gravarPares, paresNoEstado, paresDoWorker, registrarUso, consolidar };
