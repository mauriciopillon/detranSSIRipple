// Gateway direto para que o Caliper conte apenas o pagamento ate o ACK,
// sem contabilizar cada consulta intermediaria como uma nova operacao.
const fs = require('fs');
const crypto = require('crypto');
const grpc = require('@grpc/grpc-js');
const { connect, signers } = require('@hyperledger/fabric-gateway');

function abrirFabric(rede, timeoutMs) {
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
  const contrato = gateway.getNetwork(rede.channels[0].channelName).getContract('cc_ibc');
  return {
    async enviar(canal, vp, timeoutNs, informarTx) {
      let submitIniciado = false;
      let commitConfirmado = false;
      try {
        const proposta = contrato.newProposal('EnviarPagamento', {
          arguments: [canal, JSON.stringify(vp), timeoutNs],
        });
        informarTx(proposta.getTransactionId());
        const endossada = await proposta.endorse();
        submitIniciado = true;
        const enviada = await endossada.submit();
        const status = await enviada.getStatus();
        commitConfirmado = true;
        if (!status.successful) throw new Error('Commit Fabric invalido.');
      } catch (erro) {
        erro.envioIndeterminado = submitIniciado && !commitConfirmado;
        throw erro;
      }
    },
    async consultar(id, prazoMs) {
      const resposta = await contrato.newProposal('ConsultarPagamento', {
        arguments: [id],
      }).evaluate({ deadline: Date.now() + Math.min(timeoutMs, prazoMs) });
      return JSON.parse(Buffer.from(resposta).toString('utf8'));
    },
    fechar() { gateway.close(); client.close(); },
  };
}

module.exports = { abrirFabric };
