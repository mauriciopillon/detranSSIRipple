# Front minimo do Detran (servidor Node + pagina estatica)
#
# Build (pela pasta frontend/):
#   docker build -t detran-front:local .
FROM node:20.20.2-bookworm-slim

WORKDIR /app

# package-lock.json fixa tambem as dependencias transitivas
COPY package.json package-lock.json ./
RUN npm ci --omit=dev --no-audit --no-fund

COPY server.js ./
COPY src src
COPY routes routes
COPY public public
COPY dashboard dashboard

ENV PORT=50000
CMD ["node", "server.js"]
