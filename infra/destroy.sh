#!/usr/bin/env bash
# Supprime entièrement un environnement de preview : services, réseaux, configs, secrets
# et volumes sur TOUS les nœuds. Rejouable : relancé sur une preview déjà supprimée, il ne fait rien.
# Usage : infra/destroy.sh <env>        ex. infra/destroy.sh pr-1
#
# `docker stack rm` ne supprime ni les volumes (locaux à chaque nœud) ni les secrets externes :
# ce script s'en charge. Les volumes sont supprimés par un service « global-job » qui
# s'exécute une fois sur chaque nœud, via le socket Docker du nœud. Cela fonctionne sur
# n'importe quel Swarm, pas seulement sur le lab.
set -euo pipefail
export MSYS_NO_PATHCONV=1            # Git Bash : ne pas réécrire /var/run/docker.sock

APP_ENV=${1:?usage: destroy.sh <env>}
export DOCKER_CONTEXT=${DOCKER_CONTEXT:-lastpair-lab}
STACK="lastpair-$APP_ENV"
JOB="cleanup-$STACK"

# Garde-fou : ce script ne touche jamais la production.
case "$APP_ENV" in
  prod|production) echo "Refusé : destroy.sh ne supprime pas la production." >&2; exit 1 ;;
esac

echo "==> Services et réseaux de $STACK"
# Tâches de migration ou de seed restées en place après un déploiement interrompu.
docker service rm "$STACK-migrate" "$STACK-seed" >/dev/null 2>&1 || true
if docker stack ls --format '{{.Name}}' | grep -qx "$STACK"; then
  docker stack rm --detach=false "$STACK"
else
  echo "    déjà supprimés"
fi

echo "==> Secrets et configs de $APP_ENV"
for s in db_password redis_password admin_token; do
  docker secret rm "${APP_ENV}_$s" >/dev/null 2>&1 && echo "    secret supprimé : ${APP_ENV}_$s" || true
done
docker config ls -q --filter "label=com.docker.stack.namespace=$STACK" | xargs -r docker config rm >/dev/null

echo "==> Volumes de $STACK sur tous les nœuds"
docker service rm "$JOB" >/dev/null 2>&1 || true      # reste d'une exécution interrompue
# Sur chaque nœud : supprime les volumes de la stack, en réessayant tant qu'un conteneur
# en cours d'arrêt les utilise encore (au plus 60 s).
docker service create --quiet --detach=false --name "$JOB" \
  --mode global-job \
  --restart-condition none \
  --mount type=bind,source=/var/run/docker.sock,target=/var/run/docker.sock \
  docker:29-cli sh -c "
    for i in \$(seq 30); do
      vols=\$(docker volume ls -q --filter label=com.docker.stack.namespace=$STACK)
      [ -z \"\$vols\" ] && exit 0
      docker volume rm \$vols >/dev/null 2>&1 && echo \"\$(hostname): \$vols supprimé(s)\"
      sleep 2
    done
    echo \"\$(hostname): volumes encore utilisés : \$vols\" >&2; exit 1" >/dev/null

failed=$(docker service ps "$JOB" --format '{{.Node}} {{.CurrentState}}' | grep -v Complete || true)
docker service rm "$JOB" >/dev/null
if [ -n "$failed" ]; then
  echo "Échec du nettoyage des volumes sur : $failed" >&2
  exit 1
fi
echo "    volumes supprimés sur tous les nœuds"

echo "==> $STACK supprimé"
