.PHONY: env ferramentas up down cadastro-inicial financiar-carteiras saldo-carteiras xrplevm-deps up-xrplevm down-xrplevm channel-pagamento teste-canal-pagamento teste-envio-pagamento teste-registro-pagamento fluxo-pagamento up-fabric down-fabric clean gen-fabric-config build-relayer yui-ibc-deps handshake-fabric-indy \
	configurar-processo channel-mock channel-emissao fluxo-feliz fluxo-execucao teste-reenvio-emissao fluxo-garantias fluxo-front teste-mensagens teste-canal-emissao \
	build-relayer-image up-relayer up-relayer-pagamento down-relayer logs-relayer \
	up-front down-front up-observabilidade down-observabilidade up-recursos down-recursos \
	baia-configurar baia-limpar baia-mostrar baia-checar baia-checar-portas baia-client-fabric up-baia-indy up-baia-oraculo down-baia-indy up-baia-xrplevm \
	baia-autorizar-fabric down-baia-xrplevm up-baia-fabric up-baia-fim down-baia-fabric channel-pagamento-handshake \
	up-indy down-indy build-indy-contracts indy-deploy-ibc indy-deploy-multicall3 indy-deploy-fabric-msp indy-deploy-emissor \
	build-credenciais test-credenciais detran-artefatos detran-resolver did-novo did-resolver \
	carteira-nova carteira-mostrar detran-emitir detran-emitidas detran-revogar teste-emissao \
	imagem-servico up-servico down-servico logs-servico teste-servico up-oraculo down-oraculo logs-oraculo teste-oraculo

# enderecos entre maquinas (HOST_INDY, HOST_XRPLEVM, EXPOR_BIND): padrao local
include enderecos.mk

# -------------------------- Ferramentas --------------------------
# forge/cast, go, node, jq e yq em versoes fixas no .tools (make env); na frente
# do PATH de todas as receitas. Sem o .tools, valem as do sistema.
TOOLS=$(CURDIR)/.tools
CARGO_BIN=$(if $(CARGO_HOME),$(CARGO_HOME),$(HOME)/.cargo)/bin
export PATH := $(TOOLS)/bin:$(TOOLS)/go/bin:$(TOOLS)/node/bin:$(CARGO_BIN):$(PATH)
export GOTOOLCHAIN := local

# ---------------------------- Python ----------------------------
# venv dos scripts do host (fabric/main.py, indy-besu/scripts/gerar_compose.py)
VENV=.venv
PY=$(CURDIR)/$(VENV)/bin/python
VENV_OK=$(VENV)/.instalado

# ---------------------------- Fabric ----------------------------
FABRIC_DIR=fabric
YAML_FILE=project_config/detran_BFT.yaml
FABRIC_ARTIFACTS=$(CURDIR)/$(FABRIC_DIR)/artifacts
DETRAN_ORG_DIR=$(CURDIR)/$(FABRIC_DIR)/network/DetranNetwork/organizations/peerOrganizations/Detran.detran.com
INVOCAR=FABRIC_LOGGING_SPEC=ERROR $(FABRIC_DIR)/identidades/invocar.sh svc-detran 
REMETENTES=cc_transferencia

# --------------------------- Indy-Besu ---------------------------
INDY_DIR=indy-besu
# validadores: config/rede.yaml -> docker-compose.nos.yml (gerado)
INDY_REDE=$(INDY_DIR)/config/rede.yaml
INDY_NOS=$(INDY_DIR)/docker/docker-compose.nos.yml
INDY_COMPOSE=INDY_UID=$(shell id -u) INDY_GID=$(shell id -g) docker compose \
	-f $(INDY_DIR)/docker/docker-compose.yml -f $(INDY_NOS)
INDY_GENESIS=src_codes/indy-besu/smart_contracts/ContractsGenesis.json
INDY_ENV=NETWORK_NAME=indy_besu RPC_URL=$(INDY_RPC) MNEMONIC_INDEX=0 DEPLOYMENTS_DIR=$(CURDIR)/$(INDY_DIR)/deployments
# contratos e scripts de deploy da indy_besu
CONTRATOS_DIR=contratos
YUI_SOLIDITY_DIR=src_codes/yui-ibc-solidity

# ---------------------------- XRPLEVM ----------------------------
# chain do pagamento: quatro validadores e um observador RPC da xrplevm-a
XRPLEVM_MODULE=src_codes/xrplevm-module
XRPLEVM_CHAIN=xrplevm-a
# RPC EVM (XRPLEVM_RPC) e CometBFT (XRPLEVM_COMET) do observador: enderecos.mk
XRPLEVM_REDE=interoperability_network
# imagem gerada pelo init na primeira vez; depois o init so sobe (--no-build)
XRPLEVM_IMAGE=xrplevm-local:dev
# venv com as dependencias do src/main.py do modulo e do xrplevm/scripts/create_vp.py
XRPLEVM_VENV=xrplevm/.venv
XRPLEVM_PY=$(CURDIR)/$(XRPLEVM_VENV)/bin/python
# chave da alice do genesis (chave de teste do modulo): financia as carteiras pelo
# servico (POST /financiar, botao do front); vazia sem o submodulo
XRPLEVM_FINANCIADOR=$(shell jq -r '.accounts[] | select(.name == "alice") | .private_key' \
	$(XRPLEVM_MODULE)/config/user-accounts.json 2>/dev/null)

# ---------------------------- Relayer ----------------------------
RELAYER_DIR=relayer
FABRIC_SCRIPTS=$(RELAYER_DIR)/scripts/fabric_indy
# relayer em container: home e artefatos montados no mesmo caminho do host
RELAYER_IMAGE=detran-relayer:local
RELAYER_COMPOSE=PROJETO=$(CURDIR) RELAYER_UID=$(shell id -u) RELAYER_GID=$(shell id -g) \
	docker compose -f $(RELAYER_DIR)/docker/docker-compose.yml

# ------------------------ Credenciais (AnonCreds) ------------------------
CREDENCIAIS_DIR=credenciais
CARGO=cargo
# servico e oraculo em container (mesma imagem: recompila so o que mudou)
# RPCs vistos de dentro do container e a porta publicada (EXPOR_BIND na baia)
SERVICO_COMPOSE=PROJETO=$(CURDIR) SERVICO_UID=$(shell id -u) SERVICO_GID=$(shell id -g) \
	INDY_RPC=$(INDY_RPC_CONTAINER) XRPLEVM_RPC=$(XRPLEVM_RPC_CONTAINER) SERVICO_BIND=$(EXPOR_BIND) \
	XRPLEVM_FINANCIADOR=$(XRPLEVM_FINANCIADOR) \
	docker compose -f $(CREDENCIAIS_DIR)/docker/docker-compose.yml
# comandos detran, did e carteira dentro da imagem do servico (sem Rust no host)
CREDENCIAIS_CLI=$(SERVICO_COMPOSE) run --rm --no-deps --entrypoint /usr/local/bin/$(1) servico

# ----------------------------- Front -----------------------------
FRONT_PORT=50000
# desligada nos benchmarks de emissao e fluxo (caliper/comum/scripts/front-sem-escuta.sh)
FRONT_ESCUTA ?= ligada
FRONT_COMPOSE=PROJETO=$(CURDIR) FRONT_UID=$(shell id -u) FRONT_GID=$(shell id -g) FRONT_PORT=$(FRONT_PORT) \
	PROMETHEUS_URL=http://127.0.0.1:$(PROMETHEUS_PORT) FRONT_ESCUTA=$(FRONT_ESCUTA) SERVICO_CREDENCIAIS=$(SERVICO) \
	docker compose -f frontend/docker-compose.yml

# ------------------------ Observabilidade ------------------------
# Prometheus, Pushgateway e recursos (CPU/memoria por container) na rede do
# host, so em 127.0.0.1 (o recursos em EXPOR_BIND: na baia, o Prometheus da
# maquina do Fabric le o das outras)
# (9090 e 9091 ficam com o Prometheus do mca e o gRPC da XRPLEVM no servidor)
PROMETHEUS_PORT=9190
PUSHGATEWAY_PORT=9191
RECURSOS_PORT=8180
OBS_ENV=PROMETHEUS_PORT=$(PROMETHEUS_PORT) PUSHGATEWAY_PORT=$(PUSHGATEWAY_PORT) RECURSOS_PORT=$(RECURSOS_PORT) \
	DOCKER_GID=$(shell stat -c %g /var/run/docker.sock)
OBS_COMPOSE=$(OBS_ENV) docker compose -f observabilidade/docker-compose.yml

# ----------------------------- Testes -----------------------------
# scripts de teste com as redes no ar
FABRIC_TESTS=$(FABRIC_SCRIPTS)/test
CREDENCIAIS_TESTS=$(CREDENCIAIS_DIR)/scripts/test


# ========================= Ambiente do host =========================
# ferramentas do host (.tools) e .venv com o requirements.txt; so baixa ou
# reinstala o que mudou. Fora do make: source .tools/ativar
env: ferramentas $(VENV_OK)

ferramentas:
	@scripts/instalar_ferramentas.sh

$(VENV_OK): requirements.txt
	@echo "Criando o $(VENV) com o requirements.txt..."
	@test -x $(PY) || python3 -m venv $(VENV)
	@$(PY) -m pip install -q --disable-pip-version-check -r requirements.txt
	@touch $@

# ========================== Aplicacao inteira =========================
VIRGULA:=,
UP_ETAPAS=Indy-Besu:up-indy Fabric:up-fabric \
	Contratos_IBC_na_Indy-Besu:indy-deploy-ibc,indy-deploy-multicall3,indy-deploy-fabric-msp \
	Handshake_Fabric_-_Indy-Besu:handshake-fabric-indy Canal_de_emissão:indy-deploy-emissor,channel-emissao \
	XRPLEVM:up-xrplevm Canal_de_pagamento:channel-pagamento Serviço_de_credenciais:up-servico \
	Configuração_do_processo:configurar-processo Oráculo:up-oraculo \
	Relayers:up-relayer,up-relayer-pagamento Front:up-front
UP_ALVOS=$(foreach e,$(UP_ETAPAS),$(subst $(VIRGULA), ,$(lastword $(subst :, ,$(e)))))

up:
ifeq ($(VERBOSE),1)
	@$(MAKE) --no-print-directory env $(UP_ALVOS)
else
	@TITULO="Subindo a aplicação" SUBETAPAS=scripts/up_subetapas.tsv scripts/progresso.sh "$(MAKE)" ".logs/up/$$(date +%Y%m%d-%H%M%S)" Ferramentas_do_host:env $(UP_ETAPAS)
	@echo "Front disponivel em http://localhost:$(FRONT_PORT) (dashboard em /dashboard)"
endif

# derruba tudo, na ordem inversa da subida. Por padrao, mesmo painel do up com
# logs em .logs/down/<data>/; VERBOSE=1 mostra a saida de cada alvo no terminal
DOWN_ETAPAS=Front:down-front Relayers:down-relayer Oráculo:down-oraculo Serviço_de_credenciais:down-servico \
	Fabric:down-fabric Indy-Besu:down-indy XRPLEVM:down-xrplevm
DOWN_ALVOS=$(foreach e,$(DOWN_ETAPAS),$(subst $(VIRGULA), ,$(lastword $(subst :, ,$(e)))))

down:
ifeq ($(VERBOSE),1)
	@$(MAKE) --no-print-directory $(DOWN_ALVOS)
else
	@TITULO="Derrubando a aplicação" MENSAGEM_FIM="Tudo derrubado" SUBETAPAS=scripts/down_subetapas.tsv scripts/progresso.sh "$(MAKE)" ".logs/down/$$(date +%Y%m%d-%H%M%S)" $(DOWN_ETAPAS)
endif


# ========================== Fabric =========================
up-fabric: $(VENV_OK)
	@echo "Iniciando a rede Hyperledger Fabric..."
	@cd $(FABRIC_DIR) && $(PY) main.py -n $(YAML_FILE) --up
	@echo "Registrando a identidade do servico do Detran..."
	@$(FABRIC_DIR)/identidades/svc_detran.sh

down-fabric: $(VENV_OK)
	@echo "Parando a rede Hyperledger Fabric..."
	@cd $(FABRIC_DIR) && $(PY) main.py -n $(YAML_FILE) --clean net
	@# os clients, connections e channels do relayer da emissao morrem com a rede
	@rm -rf $(RELAYER_DIR)/home/fabric_indy

gen-fabric-config:
	@echo "Gerando os artefatos do Fabric para o relayer..."
	@cd $(FABRIC_DIR)/cmd/gen-fabric-config && go run . \
		-msp-dir "$(DETRAN_ORG_DIR)/msp" \
		-out "$(FABRIC_ARTIFACTS)" \
		-msp-id DetranMSP \
		-endorsement-policy "OR('DetranMSP.member')"

# artefatos do Detran na indy_besu e Configurar do cc_transferencia  
# artefatos do Detran (DID e CredDef da CRLV) e chave dos atestados pela API do
# servico, que publica os artefatos se a rede ainda nao tiver: o servico deve
# estar no ar (make up-servico)
configurar-processo:
	@SERVICO=$(SERVICO) $(FABRIC_DIR)/identidades/configurar_processo.sh

# clientes e veiculos de exemplo (fabric/dados_iniciais): fora do make up, que
# sobe sem carteiras nem veiculos; rodar a mao depois do make up
cadastro-inicial:
	@XRPLEVM_RPC=$(XRPLEVM_RPC) $(FABRIC_DIR)/identidades/cadastro_inicial.sh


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
channel-pagamento: channel-pagamento-handshake
	@xrplevm/scripts/autorizar_client_fabric.sh

# porta e handshake (maquina do Fabric); na baia, a autorizacao do client roda
# na maquina da XRPLEVM (make baia-autorizar-fabric)
channel-pagamento-handshake: build-relayer gen-fabric-config
	@$(INVOCAR) cc_ibc '{"function":"BindPortaMensagens","Args":["fabric-events","$(REMETENTES)"]}'
	@$(RELAYER_DIR)/scripts/xrpl_fabric/handshake.sh

build-relayer-image:
	@docker build -f $(RELAYER_DIR)/docker/Dockerfile -t $(RELAYER_IMAGE) .

# relay continuo da emissao; a imagem e refeita sempre (com o cache do Docker
# so recompila se o codigo mudou), para nao subir um relayer de outro commit
# que ficou na maquina
up-relayer:
	@docker build --quiet -f $(RELAYER_DIR)/docker/Dockerfile -t $(RELAYER_IMAGE) . >/dev/null
	@$(RELAYER_COMPOSE) up --detach relayer_fabric_indy

# relay continuo do pagamento (depois do channel-pagamento)
up-relayer-pagamento:
	@docker build --quiet -f $(RELAYER_DIR)/docker/Dockerfile -t $(RELAYER_IMAGE) . >/dev/null
	@$(RELAYER_COMPOSE) up --detach relayer_xrpl_fabric

# derruba os dois relayers
down-relayer:
	@$(RELAYER_COMPOSE) down

logs-relayer:
	@$(RELAYER_COMPOSE) logs --follow


# ========================== Indy-Besu =========================
# gera o ContractsGenesis.json (contratos Indy do genesis) no submodulo
build-indy-contracts: $(INDY_NOS)
	@test -f src_codes/indy-besu/smart_contracts/package.json || { \
		echo "Submodulo src_codes/indy-besu vazio: rode git submodule update --init --recursive"; exit 1; }
	@echo "Gerando os contratos Indy do genesis..."
	@$(INDY_COMPOSE) --profile tools run --rm --build indy-contracts-builder

# compose dos validadores a partir do rede.yaml
$(INDY_NOS): $(INDY_REDE) $(INDY_DIR)/scripts/gerar_compose.py | $(VENV_OK)
	@$(PY) $(INDY_DIR)/scripts/gerar_compose.py

# sobe o init e os N validadores; espera todos com bloco produzido
up-indy: $(INDY_NOS)
	@test -f $(INDY_GENESIS) || $(MAKE) --no-print-directory build-indy-contracts
	@echo "Subindo a indy_besu..."
	@$(INDY_COMPOSE) up --build --detach --wait

# -v apaga o volume com genesis e chaves: o proximo up gera uma chain nova
down-indy: $(INDY_NOS)
	@echo "Parando a indy_besu..."
	@$(INDY_COMPOSE) down -v --remove-orphans
	@# as credenciais das carteiras nao provam mais sem a rede em que foram emitidas
	@echo "Removendo as carteiras de teste do servico de credenciais..."
	@rm -rf $(CREDENCIAIS_DIR)/dados/carteiras

# instala as dependencias do yui-ibc-solidity 
yui-ibc-deps:
	@test -d $(YUI_SOLIDITY_DIR)/node_modules/@openzeppelin/contracts || \
		(cd $(YUI_SOLIDITY_DIR) && npm ci --no-audit --no-fund)

# deploy dos contratos ibc na indy_besu
indy-deploy-ibc: yui-ibc-deps
	@$(INDY_ENV) $(CONTRATOS_DIR)/scripts/deploy_ibc.sh

# Multicall3 em endereco fixo: o relayer junta o lote numa tx
indy-deploy-multicall3:
	@$(INDY_ENV) $(CONTRATOS_DIR)/scripts/deploy_multicall3.sh

# deploy do fabricmspclient na indy_besu e registro do client 
indy-deploy-fabric-msp:
	@$(INDY_ENV) $(CONTRATOS_DIR)/scripts/deploy_fabric_msp_client.sh

# deploy do DetranEmissor na porta emissao   
indy-deploy-emissor:
	@$(INDY_ENV) $(CONTRATOS_DIR)/scripts/deploy_detran_emissor.sh

# ========================== XRPLEVM =========================
# venv (versoes do xrplevm/constraints.txt), .env do modulo (do .env.example) e o no da XRPL 
xrplevm-deps:
	@test -x $(XRPLEVM_PY) || python3 -m venv $(XRPLEVM_VENV)
	@$(XRPLEVM_PY) -m pip install -q --disable-pip-version-check -c xrplevm/constraints.txt \
		-r $(XRPLEVM_MODULE)/requirements.txt -r xrplevm/scripts/requirements.txt
	@test -f $(XRPLEVM_MODULE)/.env || cp $(XRPLEVM_MODULE)/.env.example $(XRPLEVM_MODULE)/.env
	@test -n "$$(ls -A $(XRPLEVM_MODULE)/app 2>/dev/null)" || git submodule update --init --recursive $(XRPLEVM_MODULE)

# Inicializa a topologia DETRAN e valida consenso, observador e RPC EVM.
up-xrplevm: xrplevm-deps
	@echo "Subindo a $(XRPLEVM_CHAIN)..."
	@XRPLEVM_IMAGE=$(XRPLEVM_IMAGE) $(XRPLEVM_PY) xrplevm/scripts/rede.py up
	@echo "$(XRPLEVM_CHAIN) no ar: RPC EVM em $(XRPLEVM_RPC), bloco $$(cast block-number --rpc-url $(XRPLEVM_RPC))"

# saldo na XRPLEVM para carteiras criadas depois do cadastro-inicial (que ja
# financia os clientes); conta = endereco do DID; CARTEIRAS=nomes ou todas
financiar-carteiras:
	@XRPLEVM_RPC=$(XRPLEVM_RPC) xrplevm/scripts/financiar_carteiras.sh $(CARTEIRAS)

# saldo na XRPLEVM das carteiras, so leitura; CARTEIRAS=nomes ou todas
saldo-carteiras:
	@XRPLEVM_RPC=$(XRPLEVM_RPC) SERVICO=$(SERVICO) xrplevm/scripts/saldo_carteiras.sh $(CARTEIRAS)

# derruba e apaga o estado
down-xrplevm: xrplevm-deps
	@echo "Parando a XRPLEVM..."
	@$(XRPLEVM_PY) xrplevm/scripts/rede.py down
	@docker network rm $(XRPLEVM_REDE) >/dev/null 2>&1 || true
	@rm -rf $(RELAYER_DIR)/home/xrpl_fabric

# ========================== Credenciais =========================
build-credenciais:
	@cd $(CREDENCIAIS_DIR) && $(CARGO) build --release

# DID, schemas CNH/CRLV, CredDefs e registros de revogacao do Detran na indy_besu,
# pelo servico (publica se a rede ainda nao tiver; o servico deve estar no ar)
detran-artefatos:
	@curl -sf -X POST $(SERVICO)/artefatos | jq . \
		|| { echo "Servico de credenciais fora do ar em $(SERVICO): rode make up-servico" >&2; exit 1; }

# le os artefatos do Detran direto dos registros da indy_besu
detran-resolver: imagem-servico
	@$(call CREDENCIAIS_CLI,detran) resolver

did-novo: imagem-servico
	@$(call CREDENCIAIS_CLI,did) novo

did-resolver: imagem-servico
	@$(call CREDENCIAIS_CLI,did) resolver $(DID)

# make carteira-nova NOME=ana
carteira-nova: imagem-servico
	@$(call CREDENCIAIS_CLI,carteira) nova $(NOME)

carteira-mostrar: imagem-servico
	@$(call CREDENCIAIS_CLI,carteira) mostrar $(NOME)

# make detran-emitir TIPO=CNH CARTEIRA=ana ATRIBUTOS="categoria=B validade=20310101"
detran-emitir: imagem-servico
	@$(call CREDENCIAIS_CLI,detran) emitir $(TIPO) $(CARTEIRA) $(ATRIBUTOS)

detran-emitidas: imagem-servico
	@$(call CREDENCIAIS_CLI,detran) emitidas

# make detran-revogar TIPO=CRLV INDICE=1
detran-revogar: imagem-servico
	@$(call CREDENCIAIS_CLI,detran) revogar $(TIPO) $(INDICE)

# servico AnonCreds do Detran em container na rede do Fabric 
imagem-servico:
	@$(SERVICO_COMPOSE) build --quiet servico

up-servico:
	@mkdir -p $(CREDENCIAIS_DIR)/dados
	@$(SERVICO_COMPOSE) up --detach --build --wait servico
	@echo "Servico de credenciais em http://$(EXPOR_BIND):$(SERVICO_PORTA) (make logs-servico)"

# so o container do servico: o oraculo usa o mesmo compose
down-servico:
	@$(SERVICO_COMPOSE) rm --stop --force servico

logs-servico:
	@$(SERVICO_COMPOSE) logs --follow servico

# oraculo emissor em container (mesma imagem do servico): escuta o
# EmissaoSolicitada do DetranEmissor, revoga a anterior e grava o ack numa
# transacao, depois entrega a nova CRLV (depois do indy-deploy-emissor)
# o endereco do DetranEmissor vem da indy_besu (modulo da porta emissao no IBC
# handler, endereco fixo do relayer/configs/chains/indy_besu.json): o oraculo nao
# depende do deployments, que fica na maquina que fez o deploy
up-oraculo:
	@mkdir -p $(CREDENCIAIS_DIR)/dados
	@$(SERVICO_COMPOSE) build --quiet servico
	@ibc="$$(jq -r .chain.ibc_address $(RELAYER_DIR)/configs/chains/indy_besu.json)"; \
	emissor="$$(cast call "$$ibc" 'getIBCModuleByPort(string)(address)' emissao --rpc-url $(INDY_RPC) 2>/dev/null)"; \
	case "$$emissor" in ''|0x0000000000000000000000000000000000000000) \
		echo "DetranEmissor nao encontrado na porta emissao da indy_besu em $(INDY_RPC): rode make indy-deploy-emissor" >&2; exit 1;; esac; \
	echo "DetranEmissor em $$emissor"; \
	DETRAN_EMISSOR="$$emissor" $(SERVICO_COMPOSE) up --detach --wait oraculo
	@sleep 2
	@[ "$$(docker inspect -f '{{.State.Status}}' detran_oraculo 2>/dev/null)" = running ] \
		|| { echo "Oraculo nao subiu:"; docker logs --tail 5 detran_oraculo; exit 1; }
	@echo "Oraculo no ar (make logs-oraculo)"

down-oraculo:
	@$(SERVICO_COMPOSE) rm --stop --force oraculo

logs-oraculo:
	@$(SERVICO_COMPOSE) logs --follow oraculo


# ========================== Front =========================
up-front:
	@$(FRONT_COMPOSE) up --detach --build --wait --wait-timeout 90
	@echo "Front disponivel em http://localhost:$(FRONT_PORT) (dashboard em /dashboard)"

down-front:
	@$(FRONT_COMPOSE) down


# ===================== Observabilidade ====================
# alvos gerados da configuracao das redes; os que estiverem fora do ar so
# aparecem DOWN no Prometheus. O historico fica no volume (down -v apaga).
up-observabilidade: $(VENV_OK)
	@$(OBS_ENV) $(PY) observabilidade/scripts/gerar_prometheus.py
	@$(OBS_COMPOSE) up --detach --wait --wait-timeout 90
	@$(OBS_COMPOSE) kill -s SIGHUP prometheus >/dev/null 2>&1  # recarrega os alvos gerados
	@echo "Prometheus em http://127.0.0.1:$(PROMETHEUS_PORT), Pushgateway em :$(PUSHGATEWAY_PORT), recursos em :$(RECURSOS_PORT)"

down-observabilidade:
	@$(OBS_COMPOSE) down


# ===================== Babitonga ====================
# so o coletor de CPU/memoria, nas maquinas sem o Prometheus (baia)
up-recursos:
	@$(OBS_COMPOSE) up --detach --wait recursos

down-recursos:
	@$(OBS_COMPOSE) rm --stop --force recursos

# Maquina 1: Fabric, caliper, Relayers, front e observalidade 
# Maquina 2: Indy-besu, servico de credenciais, oraculo 
# Maquina 3: xrplevm
#   1 indy:    make up-baia-indy
#   2 xrplevm: make up-baia-xrplevm
#   3 fabric:  make up-baia-fabric
#   4 xrplevm: make baia-autorizar-fabric  e  indy: make up-baia-oraculo
#   5 fabric:  make up-baia-fim
# Antes, em cada maquina: make baia-configurar BAIA_PAPEL=... HOST_INDY=... HOST_XRPLEVM=... EXPOR_BIND=...
CLIENT_FABRIC ?= fabric-msp-0
# papel desta maquina na baia: fabric, indy ou xrplevm (baia-checar)
BAIA_PAPEL ?=
export BAIA_PAPEL
REDE_FABRIC = DetranNetwork_net

baia-configurar:
	@printf 'BAIA_PAPEL ?= %s\nHOST_INDY ?= %s\nHOST_XRPLEVM ?= %s\nEXPOR_BIND ?= %s\nSERVICO_THREADS ?= %s\n' \
		"$(BAIA_PAPEL)" "$(HOST_INDY)" "$(HOST_XRPLEVM)" "$(EXPOR_BIND)" "$(SERVICO_THREADS)" >$(BAIA_ENV)
	@echo "Gravado em $(BAIA_ENV):"; cat $(BAIA_ENV)

baia-limpar:
	@rm -f -- $(BAIA_ENV)
	@echo "Sem $(BAIA_ENV): enderecos locais (127.0.0.1)."

baia-mostrar:
	@echo "BAIA_PAPEL=$(BAIA_PAPEL) HOST_INDY=$(HOST_INDY) HOST_XRPLEVM=$(HOST_XRPLEVM) EXPOR_BIND=$(EXPOR_BIND) SERVICO_THREADS=$(SERVICO_THREADS)"
	@echo "INDY_RPC=$(INDY_RPC) SERVICO=$(SERVICO) XRPLEVM_RPC=$(XRPLEVM_RPC) XRPLEVM_COMET=$(XRPLEVM_COMET)"

# antes de subir: docker, relogio e as portas desta maquina livres
baia-checar-portas:
	@scripts/baia_checar.sh portas

# com as outras maquinas no ar: os servicos delas respondem daqui
baia-checar: env
	@scripts/baia_checar.sh servicos

# ---- maquina da Indy: indy_besu, servico (e o oraculo, depois do passo 3)
# a rede Docker do Fabric nao existe aqui: o compose do servico usa uma vazia
up-baia-indy: env
	@docker network inspect $(REDE_FABRIC) >/dev/null 2>&1 || docker network create $(REDE_FABRIC) >/dev/null
	@$(MAKE) --no-print-directory up-indy up-servico up-recursos
	@echo "Proximo: make up-baia-xrplevm na maquina da XRPLEVM (passo 2)."

up-baia-oraculo: env
	@$(MAKE) --no-print-directory up-oraculo
	@echo "Proximo (depois do baia-autorizar-fabric): make up-baia-fim na maquina do Fabric (passo 5)."

down-baia-indy:
	@$(MAKE) --no-print-directory down-oraculo down-servico down-indy down-recursos
	@docker network rm $(REDE_FABRIC) >/dev/null 2>&1 || true

# ---- maquina da XRPLEVM
up-baia-xrplevm: env
	@$(MAKE) --no-print-directory up-xrplevm up-recursos
	@echo "Proximo: make up-baia-fabric na maquina do Fabric (passo 3)."

baia-autorizar-fabric:
	@xrplevm/scripts/autorizar_client_fabric.sh $(CLIENT_FABRIC)
	@echo "Proximo: make up-baia-oraculo na maquina da Indy e make up-baia-fim na do Fabric."

down-baia-xrplevm:
	@$(MAKE) --no-print-directory down-xrplevm down-recursos

# ---- maquina do Fabric: rede, contratos na Indy, canais, depois cadastro, relayers e front
up-baia-fabric: env
	@$(MAKE) --no-print-directory up-fabric indy-deploy-ibc indy-deploy-multicall3 indy-deploy-fabric-msp handshake-fabric-indy \
		indy-deploy-emissor channel-emissao channel-pagamento-handshake
	@client="$$($(MAKE) -s --no-print-directory baia-client-fabric)"; \
	echo "Proximo (passo 4): make baia-autorizar-fabric CLIENT_FABRIC=$$client na maquina da XRPLEVM"; \
	echo "                   e make up-baia-oraculo na maquina da Indy."

# client do Fabric na XRPLEVM (passo 4); so o id, para scripts (baia_job.sh)
baia-client-fabric:
	@$(RELAYER_DIR)/build/yrly --home $(RELAYER_DIR)/home/xrpl_fabric paths list --json | \
		jq -er '.["xrplevm-a-fabric-pagamento"].src["client-id"]'

up-baia-fim:
	@$(MAKE) --no-print-directory configurar-processo cadastro-inicial up-relayer up-relayer-pagamento \
		up-front up-observabilidade

down-baia-fabric:
	@$(MAKE) --no-print-directory down-observabilidade down-front down-relayer down-fabric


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

clean: $(VENV_OK)
	@echo "Limpando arquivos"
	@cd $(FABRIC_DIR) && $(PY) main.py -n $(YAML_FILE) --clean all
