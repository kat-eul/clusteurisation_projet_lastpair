#!/usr/bin/env bash
# Déploie (ou met à jour) un environnement LastPair sur le cluster. Rejouable.
# Usage : infra/deploy.sh <env> <version> <host>
#   infra/deploy.sh prod 1.0.0 app.localhost
# Les images registry:5000/lastpair-*:<version> doivent exister (infra/lab/images.sh <version>).
set -euo pipefail
cd "$(dirname "$0")"

export APP_ENV=${1:?usage: deploy.sh <env> <version> <host>}
export VERSION=${2:?version manquante}
export HOST=${3:?host manquant}
export DOCKER_CONTEXT=${DOCKER_CONTEXT:-lastpair-lab}
STACK="lastpair-$APP_ENV"

# 1. Réseau partagé et reverse proxy (une seule fois pour tout le cluster)
docker network inspect proxy >/dev/null 2>&1 || docker network create --driver overlay --attachable proxy >/dev/null
docker stack deploy --detach=true -c proxy.yml proxy >/dev/null

# 2. Secrets propres à l'environnement, générés au premier déploiement, jamais écrits dans Git.
for s in db_password redis_password admin_token; do
  name="${APP_ENV}_$s"
  if ! docker secret inspect "$name" >/dev/null 2>&1; then
    head -c 24 /dev/urandom | base64 | tr -d '/+=\n' | docker secret create "$name" - >/dev/null
    echo "secret créé : $name"
  fi
done

# 3. La stack ; --with-registry-auth est inutile ici (registre du lab sans authentification).
docker stack deploy --detach=false --prune -c stack.yml "$STACK"

echo
docker stack services "$STACK"
echo "-> http://$HOST"
