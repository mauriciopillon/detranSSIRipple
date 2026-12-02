// Observers de transacao do benchmark gerado: o do Pushgateway so quando o
// entrypoint confirmou que a observabilidade esta no ar (CALIPER_PUSHGATEWAY).
const path = require('path');

function monitoresTransacao(workspace) {
  const url = process.env.CALIPER_PUSHGATEWAY;
  if (!url) return {};
  return {
    monitors: {
      transaction: [{
        module: '../comum/src/observers/pushgateway.js',
        options: {
          url,
          intervaloMs: 2000,
          cenario: path.basename(workspace),
          run: process.env.CALIPER_RUN_ID,
        },
      }],
    },
  };
}

module.exports = { monitoresTransacao };
