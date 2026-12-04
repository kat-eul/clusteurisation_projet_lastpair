# Runner GitHub Actions auto-hébergé du lab (label « lastpair-lab »).
# Image officielle : Ubuntu 24.04 avec git, curl, jq et le client Docker (+ buildx).
# Elle ne contient pas de démon Docker : le runner pilote le Swarm via l'API de node1.
FROM ghcr.io/actions/actions-runner:2.338.2

# Dossier du volume qui conserve l'enregistrement : créé ici pour appartenir à l'utilisateur
# « runner » (non root) quand Docker initialise le volume.
RUN mkdir -p /home/runner/.state
COPY --chmod=755 entrypoint.sh /usr/local/bin/lab-runner
ENTRYPOINT ["lab-runner"]
