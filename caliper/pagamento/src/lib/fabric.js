// Operacoes do pagamento no cc_ibc sobre o gateway comum.
const { conectarFabric, submeter, avaliar } = require('../../../comum/src/lib/fabric');

function abrirFabric(rede, timeoutMs) {
  const conexao = conectarFabric(rede, timeoutMs);
  const contrato = conexao.contrato('cc_ibc');
  return {
    async enviar(canal, vp, timeoutNs, informarTx) {
      await submeter(contrato, 'EnviarPagamento', [canal, JSON.stringify(vp), timeoutNs], informarTx);
    },
    consultar(id, prazoMs) {
      return avaliar(contrato, 'ConsultarPagamento', [id], Math.min(timeoutMs, prazoMs));
    },
    fechar: conexao.fechar,
  };
}

module.exports = { abrirFabric };
