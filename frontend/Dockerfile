# syntax=docker/dockerfile:1

# --- Étape 1 : build Vite ---
FROM node:24-alpine AS build
WORKDIR /app
COPY package.json package-lock.json ./
RUN --mount=type=cache,target=/root/.npm \
    npm ci --no-audit --no-fund
COPY index.html vite.config.js ./
COPY public ./public
COPY src ./src
RUN npm run build

# --- Étape 2 : nginx non root (écoute 8080, cf. nginx.conf) ---
FROM nginxinc/nginx-unprivileged:1.31-alpine AS runtime
ARG APP_VERSION=dev
ARG GIT_SHA=unknown
LABEL org.opencontainers.image.title="lastpair-frontend" \
      org.opencontainers.image.version="${APP_VERSION}" \
      org.opencontainers.image.revision="${GIT_SHA}"
# Correctifs de sécurité Alpine publiés après l'image de base (faille critique signalée
# par le scan) ; curl ne sert pas (le healthcheck utilise wget) : on le retire.
USER root
RUN apk upgrade --no-cache && apk del --no-cache curl
COPY nginx.conf /etc/nginx/conf.d/default.conf
COPY --from=build /app/dist /usr/share/nginx/html
USER 101
EXPOSE 8080
HEALTHCHECK --interval=10s --timeout=3s --start-period=5s --retries=3 \
  CMD ["wget", "-q", "-O", "/dev/null", "http://127.0.0.1:8080/healthz"]
