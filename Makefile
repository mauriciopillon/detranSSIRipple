.PHONY: up-fabric down-fabric clean gen-fabric-config build-relayer

FABRIC_DIR=fabric
YAML_FILE=project_config/detran_BFT.yaml
DETRAN_ORG_DIR=$(CURDIR)/$(FABRIC_DIR)/network/DetranNetwork/organizations/peerOrganizations/Detran.detran.com
FABRIC_ARTIFACTS=$(CURDIR)/$(FABRIC_DIR)/artifacts
RELAYER_DIR=relayer

up-fabric:
	@echo "Iniciando a rede Hyperledger Fabric..."
	@cd $(FABRIC_DIR) && python3 main.py -n $(YAML_FILE) --up
	@echo "Registrando a identidade do servico do Detran..."
	@$(FABRIC_DIR)/identidades/svc_detran.sh

gen-fabric-config:
	@echo "Gerando os artefatos do Fabric para o relayer..."
	@cd $(FABRIC_DIR)/cmd/gen-fabric-config && go run . \
		-msp-dir "$(DETRAN_ORG_DIR)/msp" \
		-out "$(FABRIC_ARTIFACTS)" \
		-msp-id DetranMSP \
		-endorsement-policy "OR('DetranMSP.member')"

build-relayer:
	@echo "Compilando o yrly..."
	@cd $(RELAYER_DIR) && go build -o build/yrly .

down-fabric:
	@echo "Parando a rede Hyperledger Fabric..."
	@cd $(FABRIC_DIR) && python3 main.py -n $(YAML_FILE) --clean net 

clean:
	@echo "Limpando arquivos"
	@cd $(FABRIC_DIR) && python3 main.py -n $(YAML_FILE) --clean all