// Copyright (c) 2026 Rian Carlos Valcanaia - Licensed under MIT License
//
// Acesso ao ConsultaPartesTeste na indy_besu, que faz o papel dos registros
// Indy ate a T23: grava DIDs (com o hash do documento) e VCs, e lista o que foi
// gravado pelos eventos DIDGravado/VCGravada.

const fs = require('fs');
const { ethers } = require('ethers');
const { indy } = require('./config');

const ABI = [
  'function setDID(string did, bool ativo, string hashDoc)',
  'function setVC(string id, bool ativa, string emissor)',
  'function registroDID(string did) view returns (bool ativo, string hashDoc)',
  'function registroVC(string id) view returns (bool ativa, string emissor)',
  'event DIDGravado(string did, bool ativo, string hashDoc)',
  'event VCGravada(string id, bool ativa, string emissor)',
];

// o endereco muda a cada deploy: le o deployments a cada chamada
function app() {
  const deploy = JSON.parse(fs.readFileSync(indy.deployments, 'utf8'));
  if (!deploy.consulta_partes) {
    throw new Error('ConsultaPartesTeste sem deploy (make indy-deploy-consulta)');
  }
  const provider = new ethers.JsonRpcProvider(indy.rpc);
  const carteira = new ethers.Wallet(indy.chave, provider);
  return new ethers.Contract(deploy.consulta_partes, ABI, carteira);
}

// transacao legacy, como o cast --legacy dos scripts; o gasPrice vem do no
// (eth_gasPrice), que recusa valor abaixo do minimo configurado
const txLegacy = { type: 0 };

// hash do documento do DID, como o servico calcula ao ler o documento
const hashDocumento = (documento) => ethers.id(documento);

async function gravarDID(did, ativo, hashDoc) {
  const tx = await app().setDID(did, ativo, hashDoc, txLegacy);
  await tx.wait();
  return tx.hash;
}

async function gravarVC(id, ativa, emissor) {
  const tx = await app().setVC(id, ativa, emissor, txLegacy);
  await tx.wait();
  return tx.hash;
}

async function lerDID(did) {
  const [ativo, hashDoc] = await app().registroDID(did);
  return { did, ativo, hashDoc };
}

// estado atual de cada DID/VC: o ultimo evento de cada id
async function listar(evento, chave) {
  const c = app();
  const logs = await c.queryFilter(c.filters[evento](), 0);
  const atual = new Map();
  for (const log of logs) {
    atual.set(log.args[0], log.args);
  }
  return [...atual.values()].map(chave);
}

const listarDIDs = () => listar('DIDGravado', (a) => ({ did: a[0], ativo: a[1], hashDoc: a[2] }));
const listarVCs = () => listar('VCGravada', (a) => ({ id: a[0], ativa: a[1], emissor: a[2] }));

module.exports = { hashDocumento, gravarDID, gravarVC, lerDID, listarDIDs, listarVCs };
