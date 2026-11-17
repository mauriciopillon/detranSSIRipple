.PHONY: up down cadastro-inicial financiar-carteiras xrplevm-deps up-xrplevm down-xrplevm channel-pagamento teste-canal-pagamento teste-envio-pagamento teste-registro-pagamento fluxo-pagamento up-fabric down-fabric clean gen-fabric-config build-relayer yui-ibc-deps handshake-fabric-indy \
	configurar-processo channel-mock channel-emissao fluxo-feliz fluxo-execucao teste-reenvio-emissao fluxo-garantias fluxo-front teste-mensagens teste-canal-emissao \
	build-relayer-image up-relayer up-relayer-pagamento down-relayer logs-relayer \
	up-front down-front \
	up-indy down-indy build-indy-contracts indy-deploy-ibc indy-deploy-fabric-msp indy-deploy-emissor \
	build-credenciais test-credenciais detran-artefatos detran-resolver did-novo did-resolver \
	carteira-nova carteira-mostrar detran-emitir detran-emitidas detran-revogar teste-emissao \
	up-servico down-servico logs-servico teste-servico up-oraculo down-oraculo logs-oraculo teste-oraculo

# ---------------------------- Fabric ----------------------------
FABRIC_DIR=fabric
YAML_FILE=project_config/detran_BFT.yaml
FABRIC_ARTIFACTS=$(CURDIR)/$(FABRIC_DIR)/artifacts
DETRAN_ORG_DIR=$(CURDIR)/$(FABRIC_DIR)/network/DetranNetwork/organizations/peerOrganizations/Detran.detran.com
INVOCAR=FABRIC_LOGGING_SPEC=ERROR $(FABRIC_DIR)/identidades/invocar.sh svc-detran 
REMETENTES=cc_transferencia

# --------------------------- Indy-Besu ---------------------------
INDY_DIR=indy-besu
INDY_COMPOSE=INDY_UID=$(shell id -u) INDY_GID=$(shell id -g) docker compose -f $(INDY_DIR)/docker/docker-compose.yml
INDY_GENESIS=src_codes/indy-besu/smart_contracts/ContractsGenesis.json
INDY_ENV=NETWORK_NAME=indy_besu RPC_URL=http://127.0.0.1:8645 MNEMONIC_INDEX=0 DEPLOYMENTS_DIR=$(CURDIR)/$(INDY_DIR)/deployments
# contratos e scripts de deploy da indy_besu
CONTRATOS_DIR=contratos
YUI_SOLIDITY_DIR=src_codes/yui-ibc-solidity

# ---------------------------- XRPLEVM ----------------------------
# chain do pagamento: so a xrplevm-a do modulo do colega (src_codes/xrplevm-module)
XRPLEVM_MODULE=src_codes/xrplevm-module
XRPLEVM_COMPOSE=docker compose -f $(XRPLEVM_MODULE)/docker/docker-compose.yaml
XRPLEVM_CHAIN=xrplevm-a
XRPLEVM_RPC=http://127.0.0.1:8545
XRPLEVM_REDE=interoperability_network
# imagem gerada pelo init na primeira vez; depois o init so sobe (--no-build)
XRPLEVM_IMAGE=xrplevm-local:dev
# venv com as dependencias do src/main.py do modulo e do xrplevm/scripts/create_vp.py
XRPLEVM_VENV=xrplevm/.venv
XRPLEVM_PY=$(CURDIR)/$(XRPLEVM_VENV)/bin/python

# ---------------------------- Relayer ----------------------------
RELAYER_DIR=relayer
FABRIC_SCRIPTS=$(RELAYER_DIR)/scripts/fabric_indy
# relayer em container: home e artefatos montados no mesmo caminho do host
RELAYER_IMAGE=detran-relayer:local
RELAYER_COMPOSE=PROJETO=$(CURDIR) RELAYER_UID=$(shell id -u) RELAYER_GID=$(shell id -g) \
	docker compose -f $(RELAYER_DIR)/docker/docker-compose.yml

# ------------------------ Credenciais (AnonCreds) ------------------------
CREDENCIAIS_DIR=credenciais
CARGO=$(shell command -v cargo || echo $(HOME)/.cargo/bin/cargo)
SERVICO_PID=$(CREDENCIAIS_DIR)/dados/servico.pid
SERVICO_LOG=$(CREDENCIAIS_DIR)/dados/servico.log
SERVICO_ADDR=0.0.0.0:8080
ORACULO_PID=$(CREDENCIAIS_DIR)/dados/oraculo.pid
ORACULO_LOG=$(CREDENCIAIS_DIR)/dados/oraculo.log

# ----------------------------- Front -----------------------------
FRONT_PORT=50000
FRONT_COMPOSE=PROJETO=$(CURDIR) FRONT_UID=$(shell id -u) FRONT_GID=$(shell id -g) FRONT_PORT=$(FRONT_PORT) \
	docker compose -f frontend/docker-compose.yml

# ----------------------------- Testes -----------------------------
# scripts de teste com as redes no ar
FABRIC_TESTS=$(FABRIC_SCRIPTS)/test
CREDENCIAIS_TESTS=$(CREDENCIAIS_DIR)/scripts/test


# ========================== Aplicacao inteira =========================
# sobe tudo, na ordem, com o front em http://localhost:$(FRONT_PORT); a XRPLEVM e o
# channel do pagamento vem antes do configurar-processo (canal na config) e do
# cadastro-inicial (saldo das carteiras dos clientes)
up:
	@$(MAKE) --no-print-directory up-indy up-fabric indy-deploy-ibc indy-deploy-fabric-msp \
		handshake-fabric-indy indy-deploy-emissor channel-emissao up-xrplevm channel-pagamento \
		configurar-processo up-servico cadastro-inicial up-oraculo up-relayer up-relayer-pagamento \
		up-front

down:
	@$(MAKE) --no-print-directory down-front down-relayer down-oraculo down-servico down-fabric down-indy down-xrplevm

# ========================== Fabric =========================
up-fabric:
	@echo "Iniciando a rede Hyperledger Fabric..."
	@cd $(FABRIC_DIR) && python3 main.py -n $(YAML_FILE) --up
	@echo "Registrando a identidade do servico do Detran..."
	@$(FABRIC_DIR)/identidades/svc_detran.sh

down-fabric:
	@echo "Parando a rede Hyperledger Fabric..."
	@cd $(FABRIC_DIR) && python3 main.py -n $(YAML_FILE) --clean net 

gen-fabric-config:
	@echo "Gerando os artefatos do Fabric para o relayer..."
	@cd $(FABRIC_DIR)/cmd/gen-fabric-config && go run . \
		-msp-dir "$(DETRAN_ORG_DIR)/msp" \
		-out "$(FABRIC_ARTIFACTS)" \
		-msp-id DetranMSP \
		-endorsement-policy "OR('DetranMSP.member')"

# artefatos do Detran na indy_besu e Configurar do cc_transferencia (com a URL do
# servico pelo gateway da rede do Fabric: depois do up-fabric; o channel da
# emissao entra se o channel-emissao ja rodou)
configurar-processo: detran-artefatos
	@$(FABRIC_DIR)/identidades/configurar_processo.sh

# clientes e veiculos ja cadastrados antes da AuthN/Z (fabric/dados_iniciais/*.csv):
# carteiras com CNH, CRLV ao proprietario e CriarVeiculo (depois do up-servico)
cadastro-inicial:
	@$(FABRIC_DIR)/identidades/cadastro_inicial.sh


# ========================== Relayer =========================
build-relayer:
	@echo "Compilando o yrly..."
	@cd $(RELAYER_DIR) && go build -o build/yrly .

handshake-fabric-indy: build-relayer gen-fabric-config
	@$(FABRIC_SCRIPTS)/handshake.sh

# porta emissao do cc_ibc + channel emissao <-> DetranEmissor 
channel-emissao:
	@$(INVOCAR) cc_ibc '{"function":"BindPortaMensagens","Args":["emissao","$(REMETENTES)"]}'
	@MSG_PATH_FILE=$(CURDIR)/$(RELAYER_DIR)/configs/path/fabric_detran_indy_emissao_path.json \
		MSG_PATH_NAME=fabric_detran-indy_besu-emissao $(FABRIC_SCRIPTS)/mensagens.sh

# pagamento: porta fabric-events do cc_ibc (remetente cc_transferencia), handshake
# XRPLEVM <-> Fabric (home relayer/home/xrpl_fabric) e autorizacao do client do
# Fabric na XRPLEVM por governanca (depois do up-xrplevm e do up-fabric)
channel-pagamento: build-relayer gen-fabric-config
	@$(INVOCAR) cc_ibc '{"function":"BindPortaMensagens","Args":["fabric-events","$(REMETENTES)"]}'
	@$(RELAYER_DIR)/scripts/xrpl_fabric/handshake.sh
	@xrplevm/scripts/autorizar_client_fabric.sh

build-relayer-image:
	@docker build -f $(RELAYER_DIR)/docker/Dockerfile -t $(RELAYER_IMAGE) .

# relay continuo da emissao (gera a imagem na primeira vez)
up-relayer:
	@docker image inspect $(RELAYER_IMAGE) >/dev/null 2>&1 || $(MAKE) --no-print-directory build-relayer-image
	@$(RELAYER_COMPOSE) up --detach relayer_fabric_indy

# relay continuo do pagamento (depois do channel-pagamento)
up-relayer-pagamento:
	@docker image inspect $(RELAYER_IMAGE) >/dev/null 2>&1 || $(MAKE) --no-print-directory build-relayer-image
	@$(RELAYER_COMPOSE) up --detach relayer_xrpl_fabric

# derruba os dois relayers
down-relayer:
	@$(RELAYER_COMPOSE) down

logs-relayer:
	@$(RELAYER_COMPOSE) logs --follow


# ========================== Indy-Besu =========================
# gera o ContractsGenesis.json (contratos Indy do genesis) no submodulo
build-indy-contracts:
	@echo "Gerando os contratos Indy do genesis..."
	@$(INDY_COMPOSE) --profile tools run --rm indy-contracts-builder

up-indy:
	@test -f $(INDY_GENESIS) || $(MAKE) --no-print-directory build-indy-contracts
	@echo "Subindo a indy_besu..."
	@$(INDY_COMPOSE) up --build --detach --wait indy_besu

down-indy:
	@echo "Parando a indy_besu..."
	@$(INDY_COMPOSE) down

# instala as dependencias do yui-ibc-solidity 
yui-ibc-deps:
	@test -d $(YUI_SOLIDITY_DIR)/node_modules/@openzeppelin/contracts || \
		(cd $(YUI_SOLIDITY_DIR) && npm ci --no-audit --no-fund)

# deploy dos contratos ibc na indy_besu
indy-deploy-ibc: yui-ibc-deps
	@$(INDY_ENV) $(CONTRATOS_DIR)/scripts/deploy_ibc.sh

# deploy do fabricmspclient na indy_besu e registro do client 
indy-deploy-fabric-msp:
	@$(INDY_ENV) $(CONTRATOS_DIR)/scripts/deploy_fabric_msp_client.sh

# deploy do DetranEmissor na porta emissao   
indy-deploy-emissor:
	@$(INDY_ENV) $(CONTRATOS_DIR)/scripts/deploy_detran_emissor.sh

# ========================== XRPLEVM =========================
# venv, .env do modulo (do .env.example) e o no da XRPL (submodulo app, compilado na imagem)
xrplevm-deps:
	@test -x $(XRPLEVM_PY) || python3 -m venv $(XRPLEVM_VENV)
	@$(XRPLEVM_PY) -m pip install -q --disable-pip-version-check \
		-r $(XRPLEVM_MODULE)/requirements.txt -r xrplevm/scripts/requirements.txt
	@test -f $(XRPLEVM_MODULE)/.env || cp $(XRPLEVM_MODULE)/.env.example $(XRPLEVM_MODULE)/.env
	@test -n "$$(ls -A $(XRPLEVM_MODULE)/app 2>/dev/null)" || git submodule update --init --recursive $(XRPLEVM_MODULE)

# rede docker, imagem (compila o exrpd na primeira vez) e a xrplevm-a, ate o RPC EVM responder
up-xrplevm: xrplevm-deps
	@echo "Subindo a $(XRPLEVM_CHAIN)..."
	@cd $(XRPLEVM_MODULE) && $(XRPLEVM_PY) src/main.py init --chain $(XRPLEVM_CHAIN) \
		$$(docker image inspect $(XRPLEVM_IMAGE) >/dev/null 2>&1 && echo --no-build)
	@echo "$(XRPLEVM_CHAIN) no ar: RPC EVM em $(XRPLEVM_RPC), bloco $$(cast block-number --rpc-url $(XRPLEVM_RPC))"

# derruba e apaga o estado
# saldo na XRPLEVM para as carteiras (conta = endereco do DID); CARTEIRAS=nomes ou todas
financiar-carteiras:
	@XRPLEVM_RPC=$(XRPLEVM_RPC) xrplevm/scripts/financiar_carteiras.sh $(CARTEIRAS)

down-xrplevm:
	@echo "Parando a XRPLEVM..."
	@$(XRPLEVM_COMPOSE) down -v --remove-orphans
	@docker network rm $(XRPLEVM_REDE) >/dev/null 2>&1 || true
	@rm -rf $(RELAYER_DIR)/home/xrpl_fabric

# ========================== Credenciais =========================
build-credenciais:
	@cd $(CREDENCIAIS_DIR) && $(CARGO) build --release

# DID, schemas CNH/CRLV, CredDefs e registros de revogacao do Detran na indy_besu
detran-artefatos: build-credenciais
	@$(CREDENCIAIS_DIR)/target/release/detran artefatos

# le os artefatos do Detran direto dos registros da indy_besu
detran-resolver: build-credenciais
	@$(CREDENCIAIS_DIR)/target/release/detran resolver

did-novo: build-credenciais
	@$(CREDENCIAIS_DIR)/target/release/did novo

did-resolver: build-credenciais
	@$(CREDENCIAIS_DIR)/target/release/did resolver $(DID)

# make carteira-nova NOME=ana
carteira-nova: build-credenciais
	@$(CREDENCIAIS_DIR)/target/release/carteira nova $(NOME)

carteira-mostrar: build-credenciais
	@$(CREDENCIAIS_DIR)/target/release/carteira mostrar $(NOME)

# make detran-emitir TIPO=CNH CARTEIRA=ana ATRIBUTOS="categoria=B validade=20310101"
detran-emitir: build-credenciais
	@$(CREDENCIAIS_DIR)/target/release/detran emitir $(TIPO) $(CARTEIRA) $(ATRIBUTOS)

detran-emitidas: build-credenciais
	@$(CREDENCIAIS_DIR)/target/release/detran emitidas

# make detran-revogar TIPO=CRLV INDICE=1
detran-revogar: build-credenciais
	@$(CREDENCIAIS_DIR)/target/release/detran revogar $(TIPO) $(INDICE)

# servico AnonCreds do Detran em http://127.0.0.1:8080; escuta em todas as interfaces
# para os containers dos chaincodes alcancarem pelo gateway da rede do Fabric
up-servico: build-credenciais
	@if [ -f $(SERVICO_PID) ] && kill -0 $$(cat $(SERVICO_PID)) 2>/dev/null; then \
		echo "Servico de credenciais ja no ar (pid $$(cat $(SERVICO_PID)))"; \
	else \
		mkdir -p $(CREDENCIAIS_DIR)/dados; \
		SERVICO_ADDR=$(SERVICO_ADDR) nohup $(CREDENCIAIS_DIR)/target/release/servico > $(SERVICO_LOG) 2>&1 & echo $$! > $(SERVICO_PID); \
		sleep 2; \
		curl -sf http://127.0.0.1:8080/saude > /dev/null || { echo "Servico nao subiu:"; tail -5 $(SERVICO_LOG); exit 1; }; \
		echo "Servico de credenciais em http://127.0.0.1:8080 (log em $(SERVICO_LOG))"; \
	fi

down-servico:
	@if [ -f $(SERVICO_PID) ]; then kill $$(cat $(SERVICO_PID)) 2>/dev/null || true; rm -f $(SERVICO_PID); fi

logs-servico:
	@tail -f $(SERVICO_LOG)

# oraculo emissor: escuta o EmissaoSolicitada do DetranEmissor, revoga a CRLV
# anterior, emite a nova e grava o ack (depois do indy-deploy-emissor)
up-oraculo: build-credenciais
	@if [ -f $(ORACULO_PID) ] && kill -0 $$(cat $(ORACULO_PID)) 2>/dev/null; then \
		echo "Oraculo ja no ar (pid $$(cat $(ORACULO_PID)))"; \
	else \
		mkdir -p $(CREDENCIAIS_DIR)/dados; \
		nohup $(CREDENCIAIS_DIR)/target/release/oraculo > $(ORACULO_LOG) 2>&1 & echo $$! > $(ORACULO_PID); \
		sleep 2; \
		kill -0 $$(cat $(ORACULO_PID)) 2>/dev/null || { echo "Oraculo nao subiu:"; tail -5 $(ORACULO_LOG); exit 1; }; \
		echo "Oraculo no ar (log em $(ORACULO_LOG))"; \
	fi

down-oraculo:
	@if [ -f $(ORACULO_PID) ]; then kill $$(cat $(ORACULO_PID)) 2>/dev/null || true; rm -f $(ORACULO_PID); fi

logs-oraculo:
	@tail -f $(ORACULO_LOG)


# ========================== Front =========================
up-front:
	@$(FRONT_COMPOSE) up --detach --build
	@echo "Front disponivel em http://localhost:$(FRONT_PORT)"

down-front:
	@$(FRONT_COMPOSE) down


# ========================== Testes ==========================
# porta detran do cc_ibc + channel detran <-> IBCMockApp do YUI (porta mock), para o teste-mensagens
channel-mock:
	@$(INVOCAR) cc_ibc '{"function":"BindPortaMensagens","Args":["detran","$(REMETENTES)"]}'
	@MSG_PATH_FILE=$(CURDIR)/$(RELAYER_DIR)/configs/path/test/fabric_detran_indy_mock_path.json \
		MSG_PATH_NAME=fabric_detran-indy_besu-mock $(FABRIC_SCRIPTS)/mensagens.sh

fluxo-feliz:
	@$(FABRIC_TESTS)/fluxo_feliz.sh

# execucao do contrato de ponta a ponta e auditoria de privacidade  
fluxo-execucao:
	@$(FABRIC_TESTS)/fluxo_execucao.sh

# garantias pelo front: oraculo fora do ar, front fora do ar e pacote expirado,
# todos concluindo, e auditoria de privacidade
fluxo-garantias:
	@$(FABRIC_TESTS)/fluxo_garantias.sh

# pedido de emissao expirado (relayer parado, timeout curto) reenviado ate concluir
teste-reenvio-emissao:
	@$(FABRIC_TESTS)/teste_reenvio_emissao.sh

# fluxo pelo front, da AuthN/Z a execucao, e auditoria de privacidade (channel-emissao,
# configurar-processo, up-servico, up-oraculo, up-relayer e up-front)
fluxo-front:
	@$(FABRIC_TESTS)/fluxo_front.sh

teste-mensagens:
	@$(INVOCAR) cc_ibc '{"function":"BindPortaMensagens","Args":["detran","$(REMETENTES),cc_ibc"]}'
	@$(FABRIC_TESTS)/teste_mensagens.sh

# pacotes SolicitaEmissaoCRLV pelo channel-emissao
# pagamento pelo channel-pagamento direto no cc_ibc: VP da alice paga o bob na XRPLEVM
teste-canal-pagamento:
	@$(INVOCAR) cc_ibc '{"function":"BindPortaMensagens","Args":["fabric-events","$(REMETENTES),cc_ibc"]}'
	@$(RELAYER_DIR)/scripts/xrpl_fabric/test/teste_canal_pagamento.sh; status=$$?; \
		$(INVOCAR) cc_ibc '{"function":"BindPortaMensagens","Args":["fabric-events","$(REMETENTES)"]}'; exit $$status

# envio do pagamento de um pedido pelo cc_transferencia (VP conferida antes do cc_ibc)
teste-envio-pagamento:
	@$(RELAYER_DIR)/scripts/xrpl_fabric/test/teste_envio_pagamento.sh

# registro do pagamento (rejected e depois success) ate a conclusao do pedido
teste-registro-pagamento:
	@$(RELAYER_DIR)/scripts/xrpl_fabric/test/teste_registro_pagamento.sh

# pagamento pelo front com rejected, reverted (conta do vendedor delegada a um
# contrato que reverte) e timeout ate a conclusao, e auditoria das tres chains
fluxo-pagamento:
	@$(RELAYER_DIR)/scripts/xrpl_fabric/test/fluxo_pagamento.sh

teste-canal-emissao:
	@$(INVOCAR) cc_ibc '{"function":"BindPortaMensagens","Args":["emissao","$(REMETENTES),cc_ibc"]}'
	@$(FABRIC_TESTS)/teste_canal_emissao.sh; status=$$?; \
		$(INVOCAR) cc_ibc '{"function":"BindPortaMensagens","Args":["emissao","$(REMETENTES)"]}'; exit $$status

# oraculo pelo channel-emissao: CRLV anterior revogada, nova na carteira do
# comprador e ack gravado; oraculo fora do ar e comprador sem carteira emitidos
# depois, sem recusa (up-servico e up-oraculo)
teste-oraculo:
	@$(INVOCAR) cc_ibc '{"function":"BindPortaMensagens","Args":["emissao","$(REMETENTES),cc_ibc"]}'
	@$(FABRIC_TESTS)/teste_oraculo.sh; status=$$?; \
		$(INVOCAR) cc_ibc '{"function":"BindPortaMensagens","Args":["emissao","$(REMETENTES)"]}'; exit $$status

# servico pelo HTTP: prova valida, assinatura de outra carteira, predicado falso, revogada
teste-servico:
	@$(CREDENCIAIS_TESTS)/teste_servico.sh

# emissao, provas e revogacao contra a indy_besu
teste-emissao: build-credenciais
	@$(CREDENCIAIS_TESTS)/teste_emissao.sh

test-credenciais:
	@cd $(CREDENCIAIS_DIR) && $(CARGO) test

clean:
	@echo "Limpando arquivos"
	@cd $(FABRIC_DIR) && python3 main.py -n $(YAML_FILE) --clean all
