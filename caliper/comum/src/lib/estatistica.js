// Distribuicao de latencias com os seletores mean, median, p95 e p99.
function distribuicao(valores, metricas) {
  const ordenados = valores.filter(Number.isFinite).sort((a, b) => a - b);
  if (!ordenados.length) return null;
  const percentil = (p) => ordenados[Math.max(0, Math.ceil(p * ordenados.length) - 1)];
  const resultado = { amostras: ordenados.length };
  if (metricas.mean) resultado.media = ordenados.reduce((soma, n) => soma + n, 0) / ordenados.length;
  if (metricas.median) resultado.mediana = ordenados.length % 2 ? ordenados[(ordenados.length - 1) / 2]
    : (ordenados[ordenados.length / 2 - 1] + ordenados[ordenados.length / 2]) / 2;
  if (metricas.p95) resultado.p95 = percentil(0.95);
  if (metricas.p99) resultado.p99 = percentil(0.99);
  return resultado;
}

module.exports = { distribuicao };
