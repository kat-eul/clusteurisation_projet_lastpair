#!/usr/bin/env bash
# Crée (première fois) ou relance le runner GitHub Actions auto-hébergé du lab.
# Il exécute les jobs `runs-on: [self-hosted, lastpair-lab]` (pr.yml, release.yml, pr-closed.yml)
# dans un conteneur du réseau du lab, et pilote le Swarm via l'API de node1.
#
# Usage :
#   RUNNER_TOKEN=<jeton> ./runner.sh   première fois : enregistre le runner sur le dépôt
#   ./runner.sh                        ensuite : (re)démarre le runner déjà enregistré
#   ./runner.sh --optional             idem, sans erreur s'il n'est pas encore enregistré (up.sh)
#
# Jeton d'enregistrement (valable 1 h, inutile ensuite) : sur GitHub, Settings > Actions >
# Runners > New self-hosted runner (valeur après --token), ou avec la CLI GitHub :
#   gh api -X POST repos/<owner>/<repo>/actions/runners/registration-token --jq .token
# Variables facultatives : RUNNER_URL (défaut : remote origin), RUNNER_NAME (défaut : lastpair-lab-<machine>).
set -euo pipefail
cd "$(dirname "$0")"
export MSYS_NO_PATHCONV=1            # Git Bash sous Windows : ne pas réécrire les chemins
export COMPOSE_PROFILES=runner

OPTIONAL=false
[ "${1:-}" = "--optional" ] && OPTIONAL=true

# URL du dépôt, déduite du remote Git (https ou ssh).
if [ -z "${RUNNER_URL:-}" ]; then
  remote=$(git remote get-url origin)
  remote=${remote%.git}
  RUNNER_URL=${remote/#git@github.com:/https://github.com/}
fi
export RUNNER_URL
# Nom propre à la machine : deux membres de l'équipe ne se remplacent pas mutuellement.
export RUNNER_NAME=${RUNNER_NAME:-lastpair-lab-$(hostname | tr '[:upper:]' '[:lower:]')}
export RUNNER_TOKEN=${RUNNER_TOKEN:-}

echo "==> Runner GitHub Actions ($RUNNER_NAME -> $RUNNER_URL)"
docker compose build -q runner

registered() { docker compose run --rm --no-deps -T --entrypoint test runner -f /home/runner/.state/.runner; }
if ! registered && [ -z "$RUNNER_TOKEN" ]; then
  msg="runner non enregistré : relancer avec RUNNER_TOKEN=<jeton> ./runner.sh (voir l'en-tête du script)"
  if $OPTIONAL; then echo "    $msg"; exit 0; fi
  echo "ERREUR : $msg" >&2; exit 1
fi

docker compose up -d runner

# Prêt quand il écoute les jobs ; en cas d'échec, on montre son journal.
for _ in $(seq 60); do
  if docker compose logs runner 2>/dev/null | grep -q "Listening for Jobs"; then
    echo "    runner en ligne (label lastpair-lab)"
    exit 0
  fi
  [ "$(docker compose ps -a --format '{{.State}}' runner)" = running ] || break
  sleep 2
done
docker compose logs --tail 20 runner >&2
echo "ERREUR : le runner n'est pas en ligne" >&2
exit 1
