.PHONY: up test clean caliper-pagamento

# Preparacao do Caliper; as chains e o relayer devem estar ativos.
up:
	@bash pagamento/scripts/executar.sh build
	@bash pagamento/scripts/executar.sh preparar
	@bash pagamento/scripts/financiar-contas.sh

# Executa o benchmark usando o ambiente e as contas ja preparados.
# O cc_ibc so envia direto durante a rodada; a saida sempre restaura.
test:
	@bash -c 'trap "bash pagamento/scripts/autorizar-pagamento.sh restaurar" EXIT; \
		set -e; bash pagamento/scripts/autorizar-pagamento.sh liberar; \
		bash pagamento/scripts/executar.sh pagamento'

# Restaura os remetentes e limpa configuracoes geradas, preservando contas, reservas e resultados.
clean:
	@bash pagamento/scripts/autorizar-pagamento.sh restaurar
	@bash pagamento/scripts/limpar.sh

# Complemento dos comandos make up/test/clean caliper-pagamento.
caliper-pagamento:
	@:
