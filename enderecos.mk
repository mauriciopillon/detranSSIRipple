# Enderecos entre maquinas. Padrao: tudo nesta maquina (o make up local).
# Na baia, cada maquina informa onde estao as outras, por exemplo na flores:
#   make <alvo> HOST_INDY=10.10.20.156 HOST_XRPLEVM=10.10.20.157
# e, nas maquinas que expoem portas para as outras (servico e metricas):
#   make <alvo> EXPOR_BIND=0.0.0.0
# Incluido pelo Makefile da raiz e pelo caliper/Makefile; exportado para os
# scripts e os docker compose chamados pelas receitas.

# Na baia, make baia-configurar grava os valores desta maquina em .baia.env
# (fora do git), lido aqui: os comandos seguintes nao repetem os IPs. Valores na
# linha de comando continuam valendo por cima; make baia-limpar volta ao local.
BAIA_ENV := $(dir $(lastword $(MAKEFILE_LIST))).baia.env
-include $(BAIA_ENV)

# maquina da indy_besu, do servico de credenciais e do oraculo
HOST_INDY ?= 127.0.0.1
# maquina da XRPLEVM
HOST_XRPLEVM ?= 127.0.0.1
# endereco em que o servico (8080) e as metricas escutam no host: 127.0.0.1 so
# para esta maquina, 0.0.0.0 para a rede da baia
EXPOR_BIND ?= 127.0.0.1

SERVICO_PORTA ?= 8080
# threads de atendimento do servico de credenciais (cada uma espera a RPC da
# indy_besu na verificacao)
SERVICO_THREADS ?= 16
INDY_RPC_PORT ?= 8645
XRPLEVM_EVM_PORT ?= 8545
XRPLEVM_RPC_PORT ?= 26657

INDY_RPC := http://$(HOST_INDY):$(INDY_RPC_PORT)
XRPLEVM_RPC := http://$(HOST_XRPLEVM):$(XRPLEVM_EVM_PORT)
XRPLEVM_COMET := http://$(HOST_XRPLEVM):$(XRPLEVM_RPC_PORT)
SERVICO := http://$(HOST_INDY):$(SERVICO_PORTA)

# Dentro de um container, 127.0.0.1 e o proprio container: o host local vira
# host.docker.internal (extra_hosts host-gateway nos composes)
local_para_container = $(if $(filter 127.0.0.1 localhost,$(1)),host.docker.internal,$(1))
INDY_RPC_CONTAINER := http://$(call local_para_container,$(HOST_INDY)):$(INDY_RPC_PORT)
XRPLEVM_RPC_CONTAINER := http://$(call local_para_container,$(HOST_XRPLEVM)):$(XRPLEVM_EVM_PORT)

export HOST_INDY HOST_XRPLEVM EXPOR_BIND SERVICO_PORTA SERVICO_THREADS INDY_RPC XRPLEVM_RPC XRPLEVM_COMET SERVICO
