.PHONY: up-fabric down-fabric clean

FABRIC_DIR=fabric
YAML_FILE=project_config/detran_BFT.yaml

up-fabric:
	@echo "Iniciando a rede Hyperledger Fabric..."
	@cd $(FABRIC_DIR) && python3 main.py -n $(YAML_FILE) --up
	@echo "Registrando a identidade do servico do Detran..."
	@$(FABRIC_DIR)/identidades/svc_detran.sh

down-fabric:
	@echo "Parando a rede Hyperledger Fabric..."
	@cd $(FABRIC_DIR) && python3 main.py -n $(YAML_FILE) --clean net 

clean:
	@echo "Limpando arquivos"
	@cd $(FABRIC_DIR) && python3 main.py -n $(YAML_FILE) --clean all

