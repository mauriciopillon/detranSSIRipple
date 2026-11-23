# ==============================================================================
# Imagem base
# ==============================================================================

# binario cast usado para interagir com os contratos IBC 
FROM ghcr.io/foundry-rs/foundry:v1.5.1 AS foundry

# binario solc nativo exigido pelo gerador de genesis do Indy-Besu.
FROM ethereum/solc:0.8.20 AS solidity

# target auxiliar executado apenas pelo servico indy-contracts-builder.
FROM node:20.20.2-bookworm AS indy-contracts-builder

COPY --from=solidity /usr/bin/solc /usr/local/bin/solc

# yarn baixado no build num cache legivel por qualquer uid: o container roda com
# o uid do host e nao deve baixar (nem perguntar) de novo
ENV COREPACK_HOME=/opt/corepack \
	COREPACK_ENABLE_DOWNLOAD_PROMPT=0

RUN corepack enable \
	&& corepack prepare yarn@1.22.22 --activate \
	&& chmod -R a+rX "$COREPACK_HOME" \
	&& solc --version \
	&& yarn --version

WORKDIR /workspace

FROM hyperledger/besu:26.7.1 AS besu

USER root

COPY --from=foundry /usr/local/bin/cast /usr/local/bin/cast

# ==============================================================================
# Aplicacao
# ==============================================================================

RUN apt-get update \
	&& apt-get install -y --no-install-recommends jq \
	&& rm -rf /var/lib/apt/lists/* \
	&& mkdir -p /opt/besu

# copia os scripts necessarios para inicializacao e configuracao da chain.
COPY scripts/init_chain.sh \
	scripts/utils.sh \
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
