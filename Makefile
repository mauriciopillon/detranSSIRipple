.PHONY: up-fabric down-fabric clean gen-fabric-config build-relayer up-besu down-besu besu-deploy-ibc besu-deploy-fabric-msp besu-deploy-consulta yui-ibc-deps handshake-fabric-besu

FABRIC_DIR=fabric
BESU_DIR=besu
RELAYER_DIR=relayer
YUI_SOLIDITY_DIR=src_codes/yui-ibc-solidity

DETRAN_ORG_DIR=$(CURDIR)/$(FABRIC_DIR)/network/DetranNetwork/organizations/peerOrganizations/Detran.detran.com

YAML_FILE=project_config/detran_BFT.yaml
FABRIC_ARTIFACTS=$(CURDIR)/$(FABRIC_DIR)/artifacts

BESU_COMPOSE=docker compose -f $(BESU_DIR)/docker/docker-compose.yml
BESU_ENV=NETWORK_NAME=besu_chain RPC_URL=http://127.0.0.1:8545 MNEMONIC_INDEX=0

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
	@$(BESU_ENV) $(BESU_DIR)/scripts/deploy_ibc.sh

# deploy do contrato fabric-msp-client na besu_chain
besu-deploy-fabric-msp:
	@$(BESU_ENV) $(BESU_DIR)/scripts/deploy_fabric_msp_client.sh

# deploy do contrato de teste que responde o ConsultaPartes
besu-deploy-consulta:
	@$(BESU_ENV) $(BESU_DIR)/scripts/deploy_consulta_partes.sh

clean:
	@echo "Limpando arquivos"
	@cd $(FABRIC_DIR) && python3 main.py -n $(YAML_FILE) --clean all