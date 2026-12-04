#!/usr/bin/env bash
# Crée ou met à jour un environnement en une commande : images, scan, déploiement.
# Pendant de destroy.sh. Appelé par la CI (runner du lab) et utilisable à la main,
# en secours si le runner est indisponible. Rejouable.
#
# Usage : infra/create.sh <env> [version]
#   infra/create.sh pr-12            -> version pr-12-<sha court>, http://pr-12.localhost
#   infra/create.sh prod 1.0.7       -> version donnée par la CI (release v1.0.7), http://app.localhost
set -euo pipefail
export MSYS_NO_PATHCONV=1
cd "$(dirname "$0")"

ENV=${1:?usage: create.sh <env> [version]}
DOMAIN=${LASTPAIR_DOMAIN:-localhost}
case "$ENV" in
  prod)
    VERSION=${2:?version obligatoire pour la production (numéro de la release, ex. 1.0.7)}
    HOST="app.$DOMAIN"
    ;;
  pr-[0-9]*)
    VERSION=${2:-$ENV-$(git rev-parse --short=7 HEAD)}
    HOST="$ENV.$DOMAIN"
    ;;
  *) echo "environnement attendu : prod ou pr-<numéro> (reçu : $ENV)" >&2; exit 1 ;;
esac

echo "##### $ENV : version $VERSION, http://$HOST"
./lab/images.sh "$VERSION"
./scan.sh "$VERSION"
./deploy.sh "$ENV" "$VERSION" "$HOST"
