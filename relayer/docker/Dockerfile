# ==============================================================================
# Imagem do relayer
# ==============================================================================
#
FROM golang:1.26.11-bookworm AS builder

WORKDIR /workspace

# modulos que o relayer/go.mod referencia via replace
COPY src_codes/yui-relayer src_codes/yui-relayer
COPY src_codes/ethereum-ibc-relay-chain src_codes/ethereum-ibc-relay-chain
COPY src_codes/ibc-hd-signer src_codes/ibc-hd-signer
COPY src_codes/besu-ibc-relay-prover src_codes/besu-ibc-relay-prover
COPY src_codes/hyperledger-fabric-msp src_codes/hyperledger-fabric-msp
COPY src_codes/cosmos-yui-app src_codes/cosmos-yui-app

# dependencias primeiro, para o cache do Docker valer quando so o codigo mudar
COPY relayer/go.mod relayer/go.sum relayer/
WORKDIR /workspace/relayer
RUN go mod download

COPY relayer/main.go relayer/altura.go ./
COPY relayer/chains chains
RUN go build -o /out/yrly .

# ==============================================================================
# Runtime
# ==============================================================================
FROM debian:12.15-slim

RUN apt-get update \
	&& apt-get install -y --no-install-recommends bash ca-certificates jq \
	&& rm -rf /var/lib/apt/lists/*

COPY --from=builder /out/yrly /usr/local/bin/yrly
COPY relayer/scripts/utils.sh /usr/local/share/relayer/utils.sh
COPY relayer/docker/relay-log.jq /usr/local/share/relayer/relay-log.jq
COPY relayer/docker/docker-entrypoint.sh /usr/local/bin/docker-entrypoint.sh
RUN chmod +x /usr/local/bin/docker-entrypoint.sh

# roda com o uid do host (user no compose), que nao existe aqui
ENV HOME=/tmp

# modos: service (padrao) e once (ver docker-entrypoint.sh)
ENTRYPOINT ["docker-entrypoint.sh"]
CMD ["service"]
