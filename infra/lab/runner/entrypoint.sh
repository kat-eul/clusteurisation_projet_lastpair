#!/usr/bin/env bash
# Point d'entrée du runner du lab :
#   1. contexte Docker « lastpair-lab » vers le manager du Swarm (attendu par les scripts d'infra) ;
#   2. enregistrement auprès de GitHub au premier démarrage, conservé dans un volume ;
#   3. attente des jobs.
set -euo pipefail
cd /home/runner
STATE=/home/runner/.state
FILES=(.runner .credentials .credentials_rsaparams)

docker context rm -f lastpair-lab >/dev/null 2>&1 || true
docker context create lastpair-lab --docker "host=${LAB_MANAGER:?LAB_MANAGER manquant}" >/dev/null

if [ -f "$STATE/.runner" ]; then
  for f in "${FILES[@]}"; do cp "$STATE/$f" .; done
  echo "Runner déjà enregistré : configuration reprise du volume."
else
  if [ -z "${RUNNER_TOKEN:-}" ]; then
    echo "Runner non enregistré et RUNNER_TOKEN absent : lancer RUNNER_TOKEN=<jeton> infra/lab/runner.sh" >&2
    exit 1
  fi
  ./config.sh --unattended --replace \
    --url "${RUNNER_URL:?RUNNER_URL manquant}" --token "$RUNNER_TOKEN" \
    --name "${RUNNER_NAME:-lastpair-lab}" --labels "${RUNNER_LABELS:-lastpair-lab}" \
    --work _work
  for f in "${FILES[@]}"; do cp "$f" "$STATE/"; done
fi

# Le jeton d'enregistrement ne doit pas être visible des jobs.
unset RUNNER_TOKEN
exec ./run.sh
