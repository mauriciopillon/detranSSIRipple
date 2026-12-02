# Caliper 0.7.1 requer Node >=22 e npm >=11.5.1, isolados do Node do frontend.
# Imagem unica: comum/ e todos os cenarios em /opt/caliper/<cenario>.
FROM node:22.19.0-bookworm-slim

WORKDIR /opt/caliper
RUN npm install --global npm@11.5.1
COPY package.json package-lock.json ./
RUN npm ci --omit=dev --no-audit --no-fund
COPY . .
RUN for cenario in */; do \
      [ -d "$cenario/src" ] && mkdir -p "$cenario/.runtime" "$cenario/results" \
        && chmod 1777 "$cenario/.runtime" "$cenario/results"; \
      if [ -d "$cenario/scripts" ]; then sed -i 's/\r$//' "$cenario"/scripts/*.sh 2>/dev/null || true; fi; \
    done

ENTRYPOINT ["bash", "/opt/caliper/comum/scripts/entrypoint.sh"]
CMD ["smoke"]
