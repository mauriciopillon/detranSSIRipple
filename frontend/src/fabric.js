// Copyright (c) 2026 Rian Carlos Valcanaia - Licensed under MIT License
//
// Conexao com o peer pelo Fabric Gateway, assinando como o servico do Detran
// (svc-detran). A conexao e aberta na primeira chamada e reaproveitada.

const fs = require('fs');
const path = require('path');
const crypto = require('crypto');
const grpc = require('@grpc/grpc-js');
const { connect, signers, CommitError, StatusCode } = require('@hyperledger/fabric-gateway');
const { fabric } = require('./config');

let gateway = null;

// primeiro arquivo de uma pasta da MSP (keystore e signcerts tem nomes variaveis)
function primeiroArquivo(dir) {
  const nome = fs.readdirSync(dir).find((f) => !f.startsWith('.'));
  if (!nome) throw new Error(`pasta vazia: ${dir}`);
  return fs.readFileSync(path.join(dir, nome));
}

function abrirGateway() {
  const msp = path.join(fabric.usersDir, `${fabric.usuario}@Detran.detran.com`, 'msp');
  const cliente = new grpc.Client(
    fabric.peerEndpoint,
    grpc.credentials.createSsl(fs.readFileSync(fabric.tlsCaPath)),
    { 'grpc.ssl_target_name_override': fabric.peerHostOverride },
  );
  return connect({
    client: cliente,
    identity: { mspId: fabric.mspId, credentials: primeiroArquivo(path.join(msp, 'signcerts')) },
    signer: signers.newPrivateKeySigner(crypto.createPrivateKey(primeiroArquivo(path.join(msp, 'keystore')))),
  });
}

function contrato(chaincode) {
  if (!gateway) gateway = abrirGateway();
  return gateway.getNetwork(fabric.canal).getContract(chaincode);
}

// a rede foi recriada (outro certificado/chave): descarta a conexao
function reiniciar() {
  if (gateway) gateway.close();
  gateway = null;
}

const texto = (bytes) => new TextDecoder().decode(bytes);

// o submit devolve um erro generico ("failed to endorse"); a mensagem do
// chaincode fica em err.details
function mensagemDoErro(err) {
  if (Array.isArray(err.details) && err.details.length > 0 && err.details[0].message) {
    return err.details[0].message;
  }
  return err.message;
}

// Commit invalido por MVCC_READ_CONFLICT (ex.: o SendPacket le o clientState
// que o UpdateClient do relayer grava no mesmo bloco): a tx nao teve efeito e
// e endossada de novo, ate TENTATIVAS_SUBMIT vezes.
const TENTATIVAS_SUBMIT = 3;

async function submeter(c, funcao, args) {
  for (let tentativa = 1; ; tentativa += 1) {
    try {
      return await c.submitTransaction(funcao, ...args);
    } catch (err) {
      const conflito = err instanceof CommitError && err.code === StatusCode.MVCC_READ_CONFLICT;
      if (!conflito || tentativa >= TENTATIVAS_SUBMIT) throw err;
    }
  }
}

async function chamar(modo, chaincode, funcao, args) {
  try {
    const c = contrato(chaincode);
    const bytes = modo === 'submit'
      ? await submeter(c, funcao, args.map(String))
      : await c.evaluateTransaction(funcao, ...args.map(String));
    return texto(bytes);
  } catch (err) {
    // UNAVAILABLE: peer fora ou rede recriada; a proxima chamada reconecta
    if (err.code === grpc.status.UNAVAILABLE) reiniciar();
    throw new Error(mensagemDoErro(err));
  }
}

// escrita: devolve o resultado como texto
const submit = (chaincode, funcao, ...args) => chamar('submit', chaincode, funcao, args);

// leitura: devolve o resultado em JSON quando for JSON
async function consulta(chaincode, funcao, ...args) {
  const resp = await chamar('evaluate', chaincode, funcao, args);
  try {
    return JSON.parse(resp);
  } catch {
    return resp;
  }
}

// eventos de chaincode a partir do proximo bloco (iterador; close() encerra)
async function eventos(chaincode) {
  if (!gateway) gateway = abrirGateway();
  try {
    return await gateway.getNetwork(fabric.canal).getChaincodeEvents(chaincode);
  } catch (err) {
    reiniciar();
    throw new Error(mensagemDoErro(err));
  }
}

module.exports = { submit, consulta, eventos, reiniciar };
