// Localiza a identidade existente; o JSON gerado referencia os arquivos,
// sem copiar certificados/chaves ou criar usuarios na rede Fabric.
const fs = require('fs');
const path = require('path');
const crypto = require('crypto');

function unicoArquivo(pasta) {
  const arquivos = fs.readdirSync(pasta, { withFileTypes: true })
    .filter((item) => !item.name.startsWith('.') && item.isFile());
  if (arquivos.length !== 1) {
    throw new Error(`Esperado um unico arquivo em ${pasta}; encontrados ${arquivos.length}.`);
  }
  return path.join(pasta, arquivos[0].name);
}

function prepararRede(projeto, workspace, ambiente = process.env) {
  const org = path.join(projeto, 'fabric', 'network', 'DetranNetwork',
    'organizations', 'peerOrganizations', 'Detran.detran.com');
  const msp = path.join(org, 'users', 'svc-detran@Detran.detran.com', 'msp');
  const certPath = unicoArquivo(path.join(msp, 'signcerts'));
  const keyPath = unicoArquivo(path.join(msp, 'keystore'));
  const tlsPath = path.join(org, 'peers', 'peer0.Detran.detran.com', 'tls', 'ca.crt');
  const certificado = new crypto.X509Certificate(fs.readFileSync(certPath));
  const chave = crypto.createPrivateKey(fs.readFileSync(keyPath));
  if (!certificado.checkPrivateKey(chave)) {
    throw new Error('A chave de svc-detran nao corresponde ao certificado.');
  }
  new crypto.X509Certificate(fs.readFileSync(tlsPath));

  const rede = JSON.parse(fs.readFileSync(path.join(__dirname, '..', 'src', 'configs', 'fabric.json'), 'utf8'));
  const identidade = rede.organizations[0].identities.certificates[0];
  identidade.clientPrivateKey.path = keyPath;
  identidade.clientSignedCert.path = certPath;
  const peer = rede.organizations[0].peers[0];
  peer.tlsCACerts.path = tlsPath;
  if (ambiente.PEER_ENDPOINT) peer.endpoint = ambiente.PEER_ENDPOINT;
  // Cenario com conector proprio em src/connectors/<cenario>.js; sem ele, o
  // adaptador Fabric do Caliper (peer-gateway).
  const conector = path.join(workspace, 'src', 'connectors', `${path.basename(workspace)}.js`);
  if (fs.existsSync(conector)) rede.caliper.blockchain = conector;

  const destino = path.join(workspace, '.runtime', 'fabric.json');
  fs.mkdirSync(path.dirname(destino), { recursive: true });
  fs.writeFileSync(destino, `${JSON.stringify(rede, null, 2)}\n`, { mode: 0o600 });
  return destino;
}

if (require.main === module) {
  try {
    const workspace = path.resolve(process.argv[2] || '.');
    const projeto = path.resolve(process.env.PROJETO || path.join(__dirname, '..', '..', '..'));
    console.log(`Configuracao gerada: ${prepararRede(projeto, workspace)}`);
  } catch (erro) {
    console.error(`Nao foi possivel preparar o Caliper: ${erro.message}`);
    process.exitCode = 1;
  }
}

module.exports = { prepararRede, unicoArquivo };
