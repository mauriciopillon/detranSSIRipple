.PHONY: up-fabric down-fabric clean gen-fabric-config build-relayer up-besu down-besu besu-deploy-ibc besu-deploy-fabric-msp besu-deploy-consulta yui-ibc-deps handshake-fabric-besu \
	channel-consulta channel-mock fluxo-feliz teste-mensagens \
	build-relayer-image up-relayer down-relayer logs-relayer \
	up-front down-front \
	up-indy down-indy build-indy-contracts indy-deploy-ibc indy-deploy-fabric-msp

FABRIC_DIR=fabric
BESU_DIR=besu
RELAYER_DIR=relayer
YUI_SOLIDITY_DIR=src_codes/yui-ibc-solidity

DETRAN_ORG_DIR=$(CURDIR)/$(FABRIC_DIR)/network/DetranNetwork/organizations/peerOrganizations/Detran.detran.com

YAML_FILE=project_config/detran_BFT.yaml
FABRIC_ARTIFACTS=$(CURDIR)/$(FABRIC_DIR)/artifacts

BESU_COMPOSE=docker compose -f $(BESU_DIR)/docker/docker-compose.yml
BESU_ENV=NETWORK_NAME=besu_chain RPC_URL=http://127.0.0.1:8545 MNEMONIC_INDEX=0 DEPLOYMENTS_DIR=$(CURDIR)/$(BESU_DIR)/deployments

INDY_DIR=indy-besu
INDY_COMPOSE=INDY_UID=$(shell id -u) INDY_GID=$(shell id -g) docker compose -f $(INDY_DIR)/docker/docker-compose.yml
INDY_GENESIS=src_codes/indy-besu/smart_contracts/ContractsGenesis.json
INDY_ENV=NETWORK_NAME=indy_besu RPC_URL=http://127.0.0.1:8645 MNEMONIC_INDEX=0 DEPLOYMENTS_DIR=$(CURDIR)/$(INDY_DIR)/deployments

# contratos e scripts de deploy comuns a besu_chain e indy_besu
CONTRATOS_DIR=contratos

FABRIC_SCRIPTS=$(RELAYER_DIR)/scripts/fabric_besu
INVOCAR=FABRIC_LOGGING_SPEC=ERROR $(FABRIC_DIR)/identidades/invocar.sh svc-detran
# chaincodes que podem enviar pela porta detran do cc_ibc
REMETENTES=cc_transferencia

# relayer em container: home e artefatos montados no mesmo caminho do host
RELAYER_IMAGE=detran-relayer:local
RELAYER_COMPOSE=PROJETO=$(CURDIR) RELAYER_UID=$(shell id -u) RELAYER_GID=$(shell id -g) \
	docker compose -f $(RELAYER_DIR)/docker/docker-compose.yml

FRONT_PORT=50000
FRONT_COMPOSE=PROJETO=$(CURDIR) FRONT_UID=$(shell id -u) FRONT_GID=$(shell id -g) FRONT_PORT=$(FRONT_PORT) \
	docker compose -f frontend/docker-compose.yml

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

# ========================== Relayer =========================
build-relayer:
	@echo "Compilando o yrly..."
	@cd $(RELAYER_DIR) && go build -o build/yrly .

handshake-fabric-besu: build-relayer gen-fabric-config
	@$(RELAYER_DIR)/scripts/fabric_besu/handshake.sh

# porta detran do cc_ibc + channel detran <-> ConsultaPartesTeste (path de consulta)
channel-consulta:
	@$(INVOCAR) cc_ibc '{"function":"BindPortaMensagens","Args":["detran","$(REMETENTES)"]}'
	@MSG_PATH_FILE=$(CURDIR)/$(RELAYER_DIR)/configs/path/fabric_detran_besu_consulta_path.json \
		MSG_PATH_NAME=fabric_detran-besu_chain-consulta $(FABRIC_SCRIPTS)/mensagens.sh

build-relayer-image:
	@docker build -f $(RELAYER_DIR)/docker/Dockerfile -t $(RELAYER_IMAGE) .

# relay continuo
up-relayer:
	@$(RELAYER_COMPOSE) up --detach

down-relayer:
	@$(RELAYER_COMPOSE) down

logs-relayer:
	@$(RELAYER_COMPOSE) logs --follow

# ========================== Besu =========================
up-besu:
	@echo "Subindo a besu_chain..."
	@$(BESU_COMPOSE) up --build --detach --wait

down-besu:
	@echo "Parando a besu_chain..."
	@$(BESU_COMPOSE) down

# instala as dependencias do yui-ibc-solidity 
yui-ibc-deps:
	@test -d $(YUI_SOLIDITY_DIR)/node_modules/@openzeppelin/contracts || \
		(cd $(YUI_SOLIDITY_DIR) && npm ci --no-audit --no-fund)

# deploy do contrato yui-ibc-solidity na besu_chain
besu-deploy-ibc: yui-ibc-deps
	@$(BESU_ENV) $(CONTRATOS_DIR)/scripts/deploy_ibc.sh

# deploy do contrato fabric-msp-client na besu_chain
besu-deploy-fabric-msp:
	@$(BESU_ENV) $(CONTRATOS_DIR)/scripts/deploy_fabric_msp_client.sh

# deploy do contrato de teste que responde o ConsultaPartes
besu-deploy-consulta:
	@$(BESU_ENV) $(BESU_DIR)/scripts/deploy_consulta_partes.sh

# ========================== Testes ==========================
channel-mock:
	@$(INVOCAR) cc_ibc '{"function":"BindPortaMensagens","Args":["detran","$(REMETENTES)"]}'
	@$(FABRIC_SCRIPTS)/mensagens.sh

fluxo-feliz:
	@$(FABRIC_SCRIPTS)/fluxo_feliz.sh

teste-mensagens:
	@$(INVOCAR) cc_ibc '{"function":"BindPortaMensagens","Args":["detran","$(REMETENTES),cc_ibc"]}'
	@$(FABRIC_SCRIPTS)/teste_mensagens.sh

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

# deploy dos contratos ibc na indy_besu
indy-deploy-ibc: yui-ibc-deps
	@$(INDY_ENV) $(CONTRATOS_DIR)/scripts/deploy_ibc.sh

# deploy do fabricmspclient na indy_besu e registro do client 
indy-deploy-fabric-msp:
	@$(INDY_ENV) $(CONTRATOS_DIR)/scripts/deploy_fabric_msp_client.sh

# ========================== Front =========================
up-front:
	@$(FRONT_COMPOSE) up --detach --build
	@echo "Front disponivel em http://localhost:$(FRONT_PORT)"

down-front:
	@$(FRONT_COMPOSE) down

clean:
	@echo "Limpando arquivos"
	@cd $(FABRIC_DIR) && python3 main.py -n $(YAML_FILE) --clean all