#!/usr/bin/env bash
# Arrête le lab. Les volumes (état du Swarm, bases, registre) sont conservés :
# ./up.sh relance le même cluster.
# ./down.sh --purge supprime aussi les volumes et le contexte : tout repart de zéro
# (le runner devra être réenregistré avec un nouveau jeton : RUNNER_TOKEN=<jeton> ./runner.sh).
set -euo pipefail
cd "$(dirname "$0")"
export COMPOSE_PROFILES=runner       # arrête aussi le runner GitHub Actions

if [ "${1:-}" = "--purge" ]; then
  docker compose down --volumes --remove-orphans
  docker context rm -f lastpair-lab >/dev/null 2>&1 || true
  echo "Lab supprimé (volumes compris)."
else
  docker compose down
  echo "Lab arrêté (volumes conservés)."
fi
