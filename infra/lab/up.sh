#!/usr/bin/env bash
# Démarre le lab et forme le Swarm de 3 nœuds. Rejouable sans effet de bord :
# un nœud déjà dans le Swarm n'est pas touché.
#
# Choix : 3 managers (node1, node2, node3), qui exécutent aussi les services.
# Avec 3 managers, le quorum Raft (2 sur 3) tient quand un nœud tombe ;
# avec 1 seul manager, sa perte bloquerait toute mise à jour du cluster.
set -euo pipefail
cd "$(dirname "$0")"
export MSYS_NO_PATHCONV=1            # Git Bash sous Windows : ne pas réécrire les chemins

CONTEXT=lastpair-lab
NODES=(node1 node2 node3)
# IP fixes (voir compose.yml). Pas de tableau associatif : le bash 3.2 de macOS ne les connaît pas.
ip_of() { case "$1" in node1) echo 172.30.0.11 ;; node2) echo 172.30.0.12 ;; node3) echo 172.30.0.13 ;; esac; }

on() { local n=$1; shift; docker compose exec -T "$n" "$@" | tr -d '\r'; }
swarm_state() { on "$1" docker info --format '{{.Swarm.LocalNodeState}}'; }

echo "==> Démarrage des conteneurs"
docker compose up -d --wait

echo "==> Formation du Swarm"
if [ "$(swarm_state node1)" != "active" ]; then
  on node1 docker swarm init --advertise-addr "$(ip_of node1)" >/dev/null
  echo "    node1 : Swarm initialisé"
else
  echo "    node1 : déjà manager"
fi

TOKEN=$(on node1 docker swarm join-token -q manager)
for n in node2 node3; do
  if [ "$(swarm_state "$n")" != "active" ]; then
    on "$n" docker swarm join --token "$TOKEN" --advertise-addr "$(ip_of "$n")" "$(ip_of node1):2377" >/dev/null
    echo "    $n : a rejoint le Swarm"
  else
    echo "    $n : déjà dans le Swarm"
  fi
done

echo "==> Contexte Docker « $CONTEXT » (pilote le cluster depuis l'hôte)"
if ! docker context inspect "$CONTEXT" >/dev/null 2>&1; then
  docker context create "$CONTEXT" --docker "host=tcp://127.0.0.1:${LAB_DOCKER_PORT:-2375}" >/dev/null
fi

docker --context "$CONTEXT" node ls

# Runner GitHub Actions : relancé s'il est déjà enregistré, enregistré si RUNNER_TOKEN est fourni.
./runner.sh --optional

cat <<EOF

Lab prêt.
  docker --context $CONTEXT node ls
  ./images.sh <version>              # construit et pousse les images dans le registre du lab
  RUNNER_TOKEN=<jeton> ./runner.sh   # enregistre le runner GitHub Actions (une seule fois)
  Registre vu par les nœuds : registry:5000
EOF
