// Copyright (c) 2026 Rian Carlos Valcanaia - Licensed under MIT License
//
// Front minimo do Detran: monta o Express com a pagina (public/), a API que
// chama os chaincodes (svc-detran) e o servico AnonCreds do Detran (credenciais
// no Indy-Besu) e o dashboard da observabilidade (dashboard/).

const path = require('path');
const express = require('express');
const { porta } = require('./src/config');

const app = express();
app.use(express.json());
app.use(express.static(path.join(__dirname, 'public')));

app.use('/api/veiculos', require('./routes/veiculos'));
app.use('/api/identidades', require('./routes/identidades'));
app.use('/api/transferencias', require('./routes/transferencias'));

// dashboard da observabilidade: pagina, uPlot (fixado no package-lock) e a API
// com consultas fixas ao Prometheus
app.use('/dashboard', express.static(path.join(__dirname, 'dashboard', 'public')));
app.use('/dashboard/vendor', express.static(path.join(__dirname, 'node_modules', 'uplot', 'dist')));
app.use('/api/dashboard', require('./dashboard/rota'));

app.listen(porta, () => console.log(`Front do Detran em http://localhost:${porta}`));

// conclui as transferencias quando o ack da emissao chega ao Fabric; desligada
// nos benchmarks de emissao e fluxo completo (o Caliper fecha os pedidos)
if (process.env.FRONT_ESCUTA === 'desligada') console.log('Escuta dos acks desligada (FRONT_ESCUTA).');
else require('./src/escuta').iniciar();
