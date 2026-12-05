// Gateway direto ao peer, usado pelos conectores proprios dos cenarios.
// Uma operacao medida pode conter varias consultas sem que o Caliper conte
// cada uma como transacao.
const fs = require('fs');
const { performance } = require('perf_hooks');
const crypto = require('crypto');
const grpc = require('@grpc/grpc-js');
const { connect, signers } = require('@hyperledger/fabric-gateway');
const { peer } = require('@hyperledger/fabric-protos');

function conectarFabric(rede, timeoutMs) {
  const org = rede.organizations[0];
  const identidade = org.identities.certificates[0];
  const peer = org.peers[0];
  const client = new grpc.Client(peer.endpoint,
    grpc.credentials.createSsl(fs.readFileSync(peer.tlsCACerts.path)), peer.grpcOptions);
  const prazo = () => ({ deadline: Date.now() + timeoutMs });
  const gateway = connect({
    client,
    identity: { mspId: org.mspid, credentials: fs.readFileSync(identidade.clientSignedCert.path) },
    signer: signers.newPrivateKeySigner(crypto.createPrivateKey(fs.readFileSync(identidade.clientPrivateKey.path))),
    endorseOptions: prazo,
    submitOptions: prazo,
    commitStatusOptions: prazo,
    evaluateOptions: prazo,
  });
  const rede0 = gateway.getNetwork(rede.channels[0].channelName);
  return {
    timeoutMs,
    contrato: (nome) => rede0.getContract(nome),
    // eventos de chaincode a partir do proximo bloco (iteravel com close())
    eventos: (nome) => rede0.getChaincodeEvents(nome),
    fechar() { gateway.close(); client.close(); },
  };
}

// Endossa, envia e espera o commit. marcas.endossado (opcional) recebe o
// performance.now() do fim do endosso. Em erro, envioIndeterminado indica que o
// envio ao orderer comecou sem confirmacao do commit; codigoValidacao traz o
// motivo quando o commit veio invalido (ex.: MVCC_READ_CONFLICT).
async function submeter(contrato, funcao, argumentos, informarTx, marcas) {
  let submitIniciado = false;
  let commitConfirmado = false;
  try {
    const proposta = contrato.newProposal(funcao, { arguments: argumentos });
    if (informarTx) informarTx(proposta.getTransactionId());
    const endossada = await proposta.endorse();
    if (marcas) marcas.endossado = performance.now();
    submitIniciado = true;
    const enviada = await endossada.submit();
    const status = await enviada.getStatus();
    commitConfirmado = true;
    if (!status.successful) {
      const erro = new Error('Commit Fabric invalido.');
      erro.codigoValidacao = status.code;
      throw erro;
    }
    return enviada.getResult();
  } catch (erro) {
    erro.envioIndeterminado = submitIniciado && !commitConfirmado;
    throw erro;
  }
}

async function avaliar(contrato, funcao, argumentos, prazoMs) {
  const resposta = await contrato.newProposal(funcao, { arguments: argumentos })
    .evaluate(prazoMs ? { deadline: Date.now() + prazoMs } : undefined);
  return JSON.parse(Buffer.from(resposta).toString('utf8'));
}

// So o codigo do erro, nunca a mensagem (pode conter prova ou VP): o codigo do
// chaincode (ex.: PROVA_INVALIDA), o de validacao do commit (ex.:
// MVCC_READ_CONFLICT) ou o status gRPC.
function motivoErro(erro) {
  if (erro.codigoValidacao !== undefined) {
    const nome = Object.keys(peer.TxValidationCode).find((k) => peer.TxValidationCode[k] === erro.codigoValidacao);
    return nome || `VALIDACAO_${erro.codigoValidacao}`;
  }
  // Os detalhes (resposta do chaincode) antes da mensagem (status gRPC, ex.: ABORTED).
  const textos = [...(erro.details || []).map((d) => d.message), erro.message].filter(Boolean);
  for (const texto of textos) {
    const codigo = /\b([A-Z][A-Z_]{5,}):/.exec(texto);
    if (codigo) return codigo[1];
  }
  return erro.code !== undefined ? `GRPC_${erro.code}` : 'DESCONHECIDO';
}

// Commit invalido por MVCC_READ_CONFLICT: a tx nao teve efeito e pode ser
// endossada de novo, ja com o estado que a derrubou.
const conflitoMvcc = (erro) => erro.codigoValidacao === peer.TxValidationCode.MVCC_READ_CONFLICT;

module.exports = { conectarFabric, submeter, avaliar, motivoErro, conflitoMvcc };
