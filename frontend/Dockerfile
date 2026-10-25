# Front minimo do Detran (servidor Node + pagina estatica)
#
# Build (pela pasta frontend/):
#   docker build -t detran-front:local .
FROM node:20-bookworm-slim

WORKDIR /app

COPY package.json ./
RUN npm install --omit=dev

COPY server.js ./
COPY src src
COPY routes routes
COPY public public

ENV PORT=50000
CMD ["node", "server.js"]
