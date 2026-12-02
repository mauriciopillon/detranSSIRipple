# Caliper 0.7.1 requer Node >=22 e npm >=11.5.1, isolados do Node do frontend.
FROM node:22.19.0-bookworm-slim

WORKDIR /opt/caliper
RUN npm install --global npm@11.5.1
COPY package.json package-lock.json ./
RUN npm ci --omit=dev --no-audit --no-fund
COPY test-params.json ./
COPY src src
COPY scripts scripts
RUN mkdir -p .runtime results \
    && chmod 1777 .runtime results \
    && sed -i 's/\r$//' scripts/*.sh

ENTRYPOINT ["bash", "/opt/caliper/scripts/entrypoint.sh"]
CMD ["smoke"]
