#!/usr/bin/env bash
# Scanne les images d'une version (Trivy) avant leur déploiement : on scanne exactement
# ce qui sera déployé, dans le registre du cluster.
# Usage : infra/scan.sh <version>
# Politique : rapport CRITICAL + HIGH à chaque fois ; seules les failles CRITICAL corrigeables bloquent.
set -euo pipefail
export MSYS_NO_PATHCONV=1

VERSION=${1:?usage: scan.sh <version>}
export DOCKER_CONTEXT=${DOCKER_CONTEXT:-lastpair-lab}
REGISTRY=${REGISTRY:-registry:5000}
# Épinglée par digest, comme le reste.
TRIVY=aquasec/trivy@sha256:6c905f47039ccead7e05e9c452b9a880e02d5a410d7eb6b70fa71fd9f7f54a36

# Trivy tourne sur un nœud du cluster (--network host) : il joint le registre du lab
# comme les nœuds eux-mêmes. Sa base de vulnérabilités est gardée dans un volume.
# Architecture des nœuds (arm64 sur Mac, amd64 sur PC) : Trivy prend amd64 par défaut.
PLATFORM="linux/$(docker version --format '{{.Server.Arch}}')"
trivy() {
  docker run --rm --network host -v lastpair-trivy-cache:/root/.cache "$TRIVY" image \
    --insecure --quiet --ignore-unfixed --image-src remote --platform "$PLATFORM" "$@"
}

status=0
for app in backend frontend; do
  image="$REGISTRY/lastpair-$app:$VERSION"
  echo "==> $image"
  trivy --severity CRITICAL,HIGH --exit-code 0 "$image"
  trivy --severity CRITICAL --exit-code 1 --format table "$image" >/dev/null || {
    echo "BLOQUANT : faille critique corrigeable dans $image" >&2
    status=1
  }
done
exit $status
