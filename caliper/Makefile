# make up|test|clean caliper-<cenario>, a partir de caliper/.
# Cenario = pasta com src/ (pagamento, smoke...). Ganchos opcionais no host em
# <cenario>/make/{up,test,clean}.sh; sem gancho valem os passos comuns.
CENARIO := $(patsubst caliper-%,%,$(filter caliper-%,$(MAKECMDGOALS)))
CENARIOS := $(filter-out comum,$(patsubst %/src,%,$(wildcard */src)))
BENCH ?= $(CENARIO)
EXECUTAR := bash comum/scripts/executar.sh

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
