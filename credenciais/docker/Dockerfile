# ==============================================================================
# Imagem do servico de credenciais (AnonCreds do Detran)
# ==============================================================================
# contexto = raiz do repositorio 

FROM rust:1.99.1-bookworm AS builder

RUN apt-get update \
	&& apt-get install -y --no-install-recommends pkg-config libssl-dev \
	&& rm -rf /var/lib/apt/lists/*

WORKDIR /workspace
COPY src_codes/indy-besu/vdr src_codes/indy-besu/vdr
COPY credenciais/Cargo.toml credenciais/Cargo.lock credenciais/rust-toolchain.toml credenciais/
COPY credenciais/src credenciais/src
COPY credenciais/config credenciais/config

# caches do registry e do target: so recompila o que mudou entre um build e outro
WORKDIR /workspace/credenciais
RUN --mount=type=cache,target=/usr/local/cargo/registry \
	--mount=type=cache,target=/usr/local/cargo/git \
	--mount=type=cache,target=/workspace/credenciais/target \
	cargo build --release --bin servico \
	&& cp target/release/servico /servico

# ==============================================================================
# Runtime
# ==============================================================================
FROM debian:bookworm-slim

RUN apt-get update \
	&& apt-get install -y --no-install-recommends ca-certificates libssl3 curl \
	&& rm -rf /var/lib/apt/lists/*

COPY --from=builder /servico /usr/local/bin/servico

EXPOSE 8080
ENTRYPOINT ["/usr/local/bin/servico"]
