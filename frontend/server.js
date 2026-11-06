// Copyright (c) 2026 Rian Carlos Valcanaia - Licensed under MIT License
//
// Front minimo do Detran: monta o Express com a pagina (public/) e a API que
// chama os chaincodes (svc-detran) e o servico AnonCreds do Detran (credenciais
// no Indy-Besu).

const path = require('path');
const express = require('express');
const { porta } = require('./src/config');

const app = express();
app.use(express.json());
app.use(express.static(path.join(__dirname, 'public')));

app.use('/api/veiculos', require('./routes/veiculos'));
app.use('/api/identidades', require('./routes/identidades'));
app.use('/api/transferencias', require('./routes/transferencias'));

app.listen(porta, () => console.log(`Front do Detran em http://localhost:${porta}`));

// conclui as transferencias quando o ack da emissao chega ao Fabric
require('./src/escuta').iniciar();
