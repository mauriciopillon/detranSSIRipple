.PHONY: up test clean caliper-pagamento

# Preparacao do Caliper; as chains e o relayer devem estar ativos.
up:
	@bash pagamento/scripts/executar.sh build
	@bash pagamento/scripts/executar.sh preparar
	@bash pagamento/scripts/financiar-contas.sh
	@bash pagamento/scripts/autorizar-pagamento.sh

# Executa o benchmark usando o ambiente e as contas ja preparados.
test:
	@bash pagamento/scripts/executar.sh pagamento

# Limpa configuracoes geradas, preservando contas, reservas e resultados.
clean:
	@bash pagamento/scripts/limpar.sh

# Complemento dos comandos make up/test/clean caliper-pagamento.
caliper-pagamento:
	@:
