# syntax=docker/dockerfile:1
# Une seule image pour api, worker, migrate et seed : seule la commande change.

ARG NODE_IMAGE=node:24-alpine

# --- Étape 1 : dépendances de production uniquement ---
FROM ${NODE_IMAGE} AS deps
WORKDIR /app
COPY package.json package-lock.json ./
RUN --mount=type=cache,target=/root/.npm \
    npm ci --omit=dev --ignore-scripts --no-audit --no-fund

# --- Étape 2 : image finale, non root, sans npm ni outils de build ---
FROM ${NODE_IMAGE} AS runtime
ENV NODE_ENV=production \
    PORT=3000
WORKDIR /app
# Correctifs de sécurité Alpine publiés après l'image de base (le scan les signalait),
# puis npm/corepack, inutiles à l'exécution : surface d'attaque réduite
RUN apk upgrade --no-cache && \
    rm -rf /usr/local/lib/node_modules/npm /usr/local/lib/node_modules/corepack \
           /usr/local/bin/npm /usr/local/bin/npx /usr/local/bin/corepack
COPY --from=deps --chown=root:root /app/node_modules ./node_modules
COPY --chown=root:root package.json ./
COPY --chown=root:root src ./src
COPY --chown=root:root migrations ./migrations

ARG APP_VERSION=dev
ARG GIT_SHA=unknown
ENV APP_VERSION=${APP_VERSION} \
    GIT_SHA=${GIT_SHA}
LABEL org.opencontainers.image.title="lastpair-backend" \
      org.opencontainers.image.version="${APP_VERSION}" \
      org.opencontainers.image.revision="${GIT_SHA}"

# Utilisateur "node" (uid 1000) fourni par l'image ; le code reste en lecture seule pour lui.
USER node
EXPOSE 3000

# Pas de curl dans l'image : on utilise fetch de Node.
# Le worker n'écoute pas de port : le healthcheck est désactivé pour lui dans la stack.
HEALTHCHECK --interval=10s --timeout=3s --start-period=15s --retries=3 \
  CMD ["node", "-e", "fetch('http://127.0.0.1:'+(process.env.PORT||3000)+'/health/live').then(r=>process.exit(r.ok?0:1)).catch(()=>process.exit(1))"]

# Forme exec : node est PID 1 et reçoit SIGTERM (arrêt propre géré dans api.js / worker.js).
CMD ["node", "src/api.js"]
