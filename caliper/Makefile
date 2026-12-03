# make up|test|clean caliper-<cenario>, a partir de caliper/.
# Cenario = pasta com src/ (pagamento, smoke...). Ganchos opcionais no host em
# <cenario>/make/{up,test,clean}.sh; sem gancho valem os passos comuns.
CENARIO := $(patsubst caliper-%,%,$(filter caliper-%,$(MAKECMDGOALS)))
CENARIOS := $(filter-out comum,$(patsubst %/src,%,$(wildcard */src)))
BENCH ?= $(CENARIO)
EXECUTAR := bash comum/scripts/executar.sh

# cast, jq e yq do make env (.tools na raiz) na frente do PATH, como no Makefile
# da raiz: a preparacao (cadastro, financiamento das contas) usa o cast no host
TOOLS := $(abspath ../.tools)
export PATH := $(TOOLS)/bin:$(TOOLS)/go/bin:$(TOOLS)/node/bin:$(PATH)

# Enderecos das outras maquinas (HOST_INDY, HOST_XRPLEVM); na baia, sobrescrevem
# o servicoUrl e o rpcUrl dos test-params.json. Nesta maquina, valem os JSON.
include ../enderecos.mk
eh_local = $(filter 127.0.0.1 localhost,$(1))
export CALIPER_SERVICO_URL := $(if $(call eh_local,$(HOST_INDY)),,$(SERVICO))
export CALIPER_XRPLEVM_RPC := $(if $(call eh_local,$(HOST_XRPLEVM)),,$(XRPLEVM_RPC))

.PHONY: up test clean checar-cenario

checar-cenario:
	@test -n "$(filter $(CENARIO),$(CENARIOS))" || { \
		echo "Use: make up|test|clean caliper-<cenario> ($(CENARIOS))" >&2; exit 1; }

# Preparacao fora da medicao; as chains e os relayers devem estar ativos.
up: checar-cenario
	@$(EXECUTAR) build
	@if [ -f $(CENARIO)/make/up.sh ]; then bash $(CENARIO)/make/up.sh; fi

# Rodada medida com o ambiente e os dados ja preparados (BENCH= escolhe o benchmark).
test: checar-cenario
	@if [ -f $(CENARIO)/make/test.sh ]; then BENCH=$(BENCH) bash $(CENARIO)/make/test.sh; \
		else $(EXECUTAR) $(CENARIO) rodar $(BENCH); fi

# Configuracoes geradas; preserva contas, reservas e resultados.
clean: checar-cenario
	@if [ -f $(CENARIO)/make/clean.sh ]; then bash $(CENARIO)/make/clean.sh; fi
	@bash comum/scripts/limpar.sh $(CENARIO)

# Complemento dos comandos make up/test/clean caliper-<cenario>.
caliper-%:
	@:
