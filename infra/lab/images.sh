#!/usr/bin/env bash
# Construit les images sur le manager du lab et les pousse dans le registre du lab.
# Usage : ./images.sh [version]     (défaut : SHA court du commit)
# Les stacks référencent ensuite registry:5000/lastpair-backend:<version>, jamais :latest.
set -euo pipefail
cd "$(dirname "$0")/../.."

CONTEXT=lastpair-lab
REGISTRY=registry:5000
SHA=$(git rev-parse --short HEAD)
VERSION=${1:-$SHA}

for app in backend frontend; do
  image="$REGISTRY/lastpair-$app:$VERSION"
  echo "==> $image"
  docker --context "$CONTEXT" build \
    --build-arg APP_VERSION="$VERSION" --build-arg GIT_SHA="$SHA" \
    -t "$image" "$app"
  docker --context "$CONTEXT" push "$image"
done
