// Copyright (c) 2026 Rian Carlos Valcanaia - Licensed under MIT License
//
// Configuracao do servidor: onde ficam o peer, a identidade do servico do
// Detran, a Indy-Besu e os arquivos gerados pelo resto do projeto. Tudo vem de
// variaveis de ambiente (o docker-compose passa os caminhos do clone); os
// padroes servem para rodar direto na raiz do repositorio.

const path = require('path');

const PROJETO = process.env.PROJETO || path.resolve(__dirname, '..', '..');
const ORG_DIR = path.join(
  PROJETO, 'fabric', 'network', 'DetranNetwork', 'organizations',
  'peerOrganizations', 'Detran.detran.com',
);

module.exports = {
  porta: Number(process.env.PORT || 50000),

  fabric: {
    peerEndpoint: process.env.PEER_ENDPOINT || 'localhost:7012',
    // nome que consta no certificado TLS do peer
    peerHostOverride: process.env.PEER_HOST_OVERRIDE || 'peer0.Detran.detran.com',
    tlsCaPath: path.join(ORG_DIR, 'peers', 'peer0.Detran.detran.com', 'tls', 'ca.crt'),
    mspId: 'DetranMSP',
    // svc-detran: identidade do servico, com o atributo papel=detran
    usuario: process.env.FABRIC_USUARIO || 'svc-detran',
    usersDir: path.join(ORG_DIR, 'users'),
    canal: 'detran-channel',
  },

  // servico AnonCreds do Detran (credenciais/, make up-servico)
  credenciais: {
    url: process.env.SERVICO_CREDENCIAIS || 'http://127.0.0.1:8080',
  },

  // ConsultaPartesTeste: ponte do resultado da verificacao para o IBC 
  indy: {
    rpc: process.env.INDY_RPC || 'http://127.0.0.1:8645',
    // dona do ConsultaPartesTeste (conta 0 do mnemonico do relayer, chave de desenvolvimento)
    chave: process.env.INDY_PK || '0xc87509a1c067bbde78beb793e6fa76530b6382a4c0241e5e4a9ec0a0f44dc0d3',
    deployments: path.join(PROJETO, 'indy-besu', 'deployments', 'indy_besu.json'),
  },

  relayer: {
    // config.json do home do relayer: de onde sai o channel de consulta
    config: path.join(PROJETO, 'relayer', 'home', 'fabric_indy', 'config', 'config.json'),
    pathConsulta: 'fabric_detran-indy_besu-consulta',
  },

  // DID do Detran (emissor das credenciais e o do Configurar): por padrao, o
  // dos artefatos publicados pelo servico de credenciais
  didDetranFixo: process.env.DID_DETRAN || '',
};
