#!/usr/bin/env bash
# Crée ou met à jour un environnement LastPair sur le cluster (production ou preview). Rejouable.
# Usage : infra/deploy.sh <env> <version> <host>
#   infra/deploy.sh prod 1.0.0 app.localhost
#   infra/deploy.sh pr-12 pr-12-abc1234 pr-12.localhost
# Les images registry:5000/lastpair-*:<version> doivent exister (infra/lab/images.sh <version>).
# BACKEND_IMAGE / FRONTEND_IMAGE peuvent être fournies directement (référence avec digest).
set -euo pipefail
cd "$(dirname "$0")"
export MSYS_NO_PATHCONV=1            # Git Bash sous Windows : ne pas réécrire les chemins

export APP_ENV=${1:?usage: deploy.sh <env> <version> <host>}
export VERSION=${2:?version manquante}
export HOST=${3:?host manquant}
export DOCKER_CONTEXT=${DOCKER_CONTEXT:-lastpair-lab}
REGISTRY=${REGISTRY:-registry:5000}
PROXY_URL=${PROXY_URL:-http://127.0.0.1:${LAB_HTTP_PORT:-80}}
STACK="lastpair-$APP_ENV"

fail() { echo "ERREUR : $*" >&2; exit 1; }

# 0. Paramètres par environnement : la production occupe node1 et node2, les previews node3.
case "$APP_ENV" in
  prod)
    export DB_NODE=${DB_NODE:-node1}
    export APP_PLACEMENT=${APP_PLACEMENT:-node.hostname != node3}
    ;;
  pr-[0-9]*)
    [[ "$APP_ENV" =~ ^pr-[0-9]+$ ]] || fail "nom d'environnement invalide : $APP_ENV"
    export DB_NODE=${DB_NODE:-node3}
    export APP_PLACEMENT=${APP_PLACEMENT:-node.hostname == node3}
    export API_REPLICAS=${API_REPLICAS:-1} FRONT_REPLICAS=${FRONT_REPLICAS:-1}
    ;;
  *) fail "environnement attendu : prod ou pr-<numéro> (reçu : $APP_ENV)" ;;
esac
SEED=${SEED:-true}   # données de départ : sans effet si la base contient déjà des drops

# 1. Images épinglées par digest : on déploie exactement ce qui a été construit (et scanné).
digest_of() {
  local image="$REGISTRY/lastpair-$1:$VERSION"
  docker pull -q "$image" >/dev/null || fail "image introuvable : $image (lancer infra/lab/images.sh $VERSION)"
  docker image inspect --format '{{range .RepoDigests}}{{println .}}{{end}}' "$image" \
    | grep "^$REGISTRY/lastpair-$1@" | head -1 | sed "s#@#:$VERSION@#"
}
export BACKEND_IMAGE=${BACKEND_IMAGE:-$(digest_of backend)}
export FRONTEND_IMAGE=${FRONTEND_IMAGE:-$(digest_of frontend)}
for image in "$BACKEND_IMAGE" "$FRONTEND_IMAGE"; do
  [[ "$image" == *@sha256:* ]] || fail "image non épinglée par digest : $image"
done
echo "==> $STACK : $VERSION"
echo "    $BACKEND_IMAGE"
echo "    $FRONTEND_IMAGE"

# 2. Réseau partagé et reverse proxy (une seule fois pour tout le cluster)
docker network inspect proxy >/dev/null 2>&1 || docker network create --driver overlay --attachable proxy >/dev/null
docker stack deploy --detach=true -c proxy.yml proxy >/dev/null

# 3. Secrets propres à l'environnement, générés au premier déploiement, jamais écrits dans Git.
for s in db_password redis_password admin_token; do
  name="${APP_ENV}_$s"
  if ! docker secret inspect "$name" >/dev/null 2>&1; then
    head -c 24 /dev/urandom | base64 | tr -d '/+=\n' | docker secret create "$name" - >/dev/null
    echo "secret créé : $name"
  fi
done

# 4. Version en service AVANT la mise à jour : en cas d'échec, toute la stack y revient.
PREV_BACKEND='' PREV_FRONTEND='' PREV_VERSION=''
if docker service inspect "${STACK}_api" "${STACK}_front" >/dev/null 2>&1; then
  PREV_BACKEND=$(docker service inspect "${STACK}_api" --format '{{.Spec.TaskTemplate.ContainerSpec.Image}}')
  PREV_FRONTEND=$(docker service inspect "${STACK}_front" --format '{{.Spec.TaskTemplate.ContainerSpec.Image}}')
  PREV_VERSION=$(docker service inspect "${STACK}_api" \
    --format '{{range .Spec.TaskTemplate.ContainerSpec.Env}}{{println .}}{{end}}' | sed -n 's/^APP_VERSION=//p')
  echo "    version en service : ${PREV_VERSION:-inconnue}"
fi

#    Premier déploiement : la base et Redis d'abord, sans aucune réplique applicative,
#    pour que les migrations passent avant le démarrage de l'API.
if ! docker stack ls --format '{{.Name}}' | grep -qx "$STACK"; then
  echo "==> Premier déploiement : base et Redis seuls"
  API_REPLICAS=0 WORKER_REPLICAS=0 FRONT_REPLICAS=0 \
    docker stack deploy --detach=false -c stack.yml "$STACK" >/dev/null
fi

# Tâche ponctuelle avec la NOUVELLE image, sur le réseau de l'environnement ; attend sa fin.
run_job() {
  local name="$STACK-$1"; shift
  docker service rm "$name" >/dev/null 2>&1 || true
  echo "==> $name : $*"
  docker service create --detach=false --quiet --name "$name" \
    --mode replicated-job --restart-condition none \
    --network "${STACK}_backend" --constraint "$APP_PLACEMENT" \
    --secret "source=${APP_ENV}_db_password,target=db_password" \
    --env DB_HOST=db --env DB_PASSWORD_FILE=/run/secrets/db_password \
    --env "APP_ENV=$APP_ENV" --env "APP_VERSION=$VERSION" \
    "$BACKEND_IMAGE" "$@" >/dev/null || true
  local state
  state=$(docker service ps "$name" --no-trunc --format '{{.CurrentState}} {{.Error}}' | head -1)
  docker service logs --raw "$name" 2>/dev/null | tail -5 || true
  docker service rm "$name" >/dev/null 2>&1 || true
  [[ "$state" == Complete* ]] || fail "$name en échec : $state"
}

# 5. Migrations : une seule fois, AVANT les nouvelles répliques (verrou PostgreSQL dans migrate.js).
#    Elles doivent rester compatibles avec la version qui tourne encore pendant la mise à jour.
run_job migrate node src/migrate.js
[ "$SEED" = true ] && run_job seed node src/seed.js

# Vérifie qu'une version est bien en service : images de chaque service, puis réponse
# de bout en bout à travers le reverse proxy. Affiche le problème et renvoie 1 sinon.
#   check <image backend> <image front> <version> <contrôler les annulations Swarm : oui|non>
check() {
  local backend=$1 front=$2 version=$3 swarm=$4 svc state image expected
  for svc in api worker front; do
    state=$(docker service inspect "${STACK}_$svc" --format '{{if .UpdateStatus}}{{.UpdateStatus.State}}{{end}}')
    image=$(docker service inspect "${STACK}_$svc" --format '{{.Spec.TaskTemplate.ContainerSpec.Image}}')
    expected=$backend; [ "$svc" = front ] && expected=$front
    if [ "$swarm" = oui ] && [[ "$state" == rollback* ]]; then
      echo "$svc : mise à jour annulée par Swarm ($state)"; return 1
    fi
    [[ "$image" == *"${expected##*@}" ]] || { echo "$svc : image en service inattendue ($image)"; return 1; }
  done
  for _ in $(seq 30); do
    curl -fsS -H "Host: $HOST" "$PROXY_URL/api/version" 2>/dev/null | grep -q "\"version\":\"$version\"" && return 0
    sleep 2
  done
  echo "http://$HOST ne répond pas avec la version $version"; return 1
}

# 6. La stack : mise à jour progressive (Swarm annule seul un service dont une réplique échoue).
echo "==> Mise à jour de l'application"
docker stack deploy --detach=false --prune -c stack.yml "$STACK" || true

# 7. Vérification. En cas d'échec, Swarm n'a annulé que le service en faute : les autres
#    tourneraient la nouvelle version. On ramène donc TOUTE la stack à la version précédente.
if ! problem=$(check "$BACKEND_IMAGE" "$FRONTEND_IMAGE" "$VERSION" oui); then
  echo "ÉCHEC : $problem" >&2
  [ -n "$PREV_BACKEND" ] || fail "pas de version précédente à restaurer (premier déploiement)"
  echo "==> Retour de toute la stack à la version ${PREV_VERSION:-précédente}"
  BACKEND_IMAGE=$PREV_BACKEND FRONTEND_IMAGE=$PREV_FRONTEND VERSION=$PREV_VERSION \
    docker stack deploy --detach=false --prune -c stack.yml "$STACK" || true
  if rb=$(check "$PREV_BACKEND" "$PREV_FRONTEND" "$PREV_VERSION" non); then
    fail "version $VERSION refusée ; toute la stack est revenue à $PREV_VERSION"
  fi
  fail "version $VERSION refusée, et le retour à $PREV_VERSION a échoué : $rb"
fi

echo
docker stack services "$STACK"
echo "-> http://$HOST sert la version $VERSION"
