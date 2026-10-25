# ==============================================================================
# Imagem base
# ==============================================================================

# binario cast usado para interagir com os contratos IBC 
FROM ghcr.io/foundry-rs/foundry:stable AS foundry

FROM hyperledger/besu:26.7.1

USER root

COPY --from=foundry /usr/local/bin/cast /usr/local/bin/cast

# ==============================================================================
# Aplicacao
# ==============================================================================

RUN mkdir -p /opt/besu

# copia os scripts necessarios para inicializacao e configuracao da chain.
COPY scripts/init_chain.sh \
	scripts/utils.sh \
	scripts/transfer_ics20.sh \
	scripts/balance_ics20.sh \
	docker/docker-entrypoint.sh \
	/opt/besu/

# Garante que os scripts possam ser executados diretamente.
RUN chmod +x /opt/besu/*.sh


# ==============================================================================
# Configuracao
# ==============================================================================

# permite conexoes externas ao container para RPC/WS/P2P.
ENV RPC_BIND_HOST=0.0.0.0


# ==============================================================================
# Portas
# ==============================================================================

# RPC HTTP - API JSON-RPC do Besu
# RPC WS   - API JSON-RPC via WebSocket
# P2P      - comunicacao entre nós
EXPOSE 8545 8546 30303

# ==============================================================================
# Inicialização
# ==============================================================================

ENTRYPOINT ["/opt/besu/docker-entrypoint.sh"]
