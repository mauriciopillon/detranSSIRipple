// Copyright (c) 2026 Rian Carlos Valcanaia - Licensed under MIT License
//
//ConsultaPartesTeste na indy_besu responde o ConsultaPartes
// do IBC com o que esta gravado nele. Depois que o servico de credenciais
// verifica as provas, o front grava ali os DIDs (com o hash do documento) e as
// VCs aprovados; a revogacao marca a VC inativa.

const fs = require('fs');
const { ethers } = require('ethers');
const { indy } = require('./config');

const ABI = [
  'function setDID(string did, bool ativo, string hashDoc)',
  'function setVC(string id, bool ativa, string emissor)',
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

module.exports = { gravarDID, gravarVC };
