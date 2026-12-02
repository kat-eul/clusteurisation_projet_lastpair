# Suivi des étapes

Journal du projet LastPair : pour chaque étape, l'objectif, ce qui a été fait et le résultat obtenu.
Les références (S1…S6) renvoient au socle décrit dans [SUJET.md](SUJET.md).

---

## Étape 1 — Les images Docker (S2)

### Objectif
Écrire un Dockerfile **multi-étapes** et **non root** pour le backend et pour le frontend, avec un `.dockerignore`, sans secret dans les images.

### Ce qui a été fait

**Backend** — `backend/Dockerfile`, `backend/.dockerignore`
- Étape `deps` : `npm ci --omit=dev --ignore-scripts`, seules les dépendances de production sont installées.
- Étape `runtime` : ne contient que `node_modules`, `package.json`, `src/` et `migrations/`.
- **Une seule image pour 4 rôles** : l'API par défaut (`node src/api.js`), et le worker, les migrations et le seed en changeant la commande dans la stack.
- **Non root** : utilisateur `node` (uid 1000). Les fichiers appartiennent à root, donc le processus ne peut pas modifier le code.
- **npm et corepack supprimés** de l'image finale : moins d'outils exposés, moins d'alertes au scan.
- **Arrêt propre** : `CMD` en forme exec, donc `node` est le PID 1 et reçoit directement le `SIGTERM` géré par `api.js` et `worker.js`. Avec `npm start`, le signal ne serait pas transmis.
- **Healthcheck** sur `/health/live`, écrit avec le `fetch` de Node, car l'image alpine n'a pas `curl`. Il ne vaut que pour l'API : pour le worker, il faudra le désactiver dans la stack.
- `APP_VERSION` et `GIT_SHA` passés en arguments de build, puis exposés en variables d'environnement et en labels OCI (affichés par `/api/version`).

**Frontend** — `frontend/Dockerfile`, `frontend/.dockerignore`
- Étape `build` : `node:24-alpine`, `npm ci` puis `npm run build` (Vite).
- Étape `runtime` : `nginxinc/nginx-unprivileged:1.31-alpine`, uid 101, écoute sur le port 8080, avec le `nginx.conf` existant (proxy `/api` vers le service `api`).
- Healthcheck avec `wget` sur `/healthz`.

**Les `.dockerignore`** excluent `node_modules`, `dist`, `test`, `coverage`, `.env*` et `.git`. Ainsi aucun secret ni dépendance locale ne part dans l'image.

### Résultat
- Les deux images se construisent (vérifié à l'étape 3, sur le cluster de lab).
- L'image backend tourne bien en non root : `uid=1000(node)`.
- Les tests du frontend ne sont **pas** lancés dans l'image, parce qu'ils lisent `backend/src/payment.js`. Ils tourneront dans la CI, sur tout le dépôt.

### Points ouverts
- `STOPSIGNAL SIGQUIT` a été retiré du Dockerfile du frontend. Sans lui, nginx s'arrête sur `SIGTERM` et coupe les connexions en cours. À remettre pour une mise à jour sans requête en erreur (S4).
- Épingler les images de base par digest (`node:24-alpine@sha256:…`) avant la production.

---

## Étape 2 — La démarche de déploiement (S1, S3)

### Objectif
Fixer la démarche générale avant d'écrire les stacks.

### Démarche retenue
1. Construire les images, les taguer par **version ou SHA, jamais `latest`**, et les pousser dans un registre que tous les nœuds peuvent joindre.
2. Écrire **un seul fichier de stack**, paramétré par environnement : front et API avec 2 répliques chacun, worker, et pour chaque environnement **sa propre base PostgreSQL et son propre Redis**, avec ses volumes, réseaux et secrets.
3. Mettre en place **un reverse proxy unique** : `app.<domaine>` pour la production, `pr-<n>.<domaine>` pour chaque preview.
4. Jouer les **migrations une seule fois**, dans un service ponctuel, avant les nouvelles répliques.
5. Déployer avec `docker stack deploy` : mise à jour progressive, rollback automatique si les healthchecks échouent.
6. Déployer d'abord à la main, la production puis une deuxième copie à côté. Ce qui entre en conflit montre ce qu'il faut paramétrer.
7. En faire deux scripts, « créer » et « supprimer » une preview, puis les brancher sur GitHub Actions.

### Résultat
Cette démarche sert de feuille de route pour les étapes suivantes.

---

## Étape 3 — Un cluster Swarm de 3 nœuds en local, en Docker-in-Docker (S1, S6)

### Objectif
Disposer de 3 nœuds Swarm distincts sur un seul poste. Le sujet accepte un « lab Docker-in-Docker » avec des noms en `.localhost`.

### Ce qui a été fait — `infra/lab/`
| Fichier | Rôle |
|---|---|
| `compose.yml` | 3 nœuds `docker:29-dind` (`node1`, `node2`, `node3`) et un registre `registry:3`, sur un réseau `172.30.0.0/24` avec des IP fixes |
| `up.sh` | Démarre le lab, forme le Swarm, crée le contexte Docker `lastpair-lab`. Peut être relancé sans effet de bord |
| `images.sh [version]` | Construit les images sur le manager et les pousse vers `registry:5000/lastpair-{backend,frontend}:<version>` |
| `down.sh [--purge]` | Arrête le lab. Les volumes sont gardés, sauf avec `--purge` |

Un `.gitattributes` force les fins de ligne LF dans les `.sh`, pour qu'ils marchent même s'ils sont récupérés depuis Windows.

### Choix et justifications
- **3 managers**, qui exécutent aussi les services. Un Swarm a besoin que la majorité de ses managers (2 sur 3) soit en ligne pour accepter des changements : le cluster tient donc la perte d'un nœud. Avec un seul manager, perdre ce nœud bloquerait tout déploiement.
- **IP fixes** : sans elles, l'adresse d'un nœud change au redémarrage du lab et le Swarm se casse.
- **Piloter le cluster depuis le poste** : on ajoute `--context lastpair-lab` aux commandes Docker. Le contexte passe par l'API Docker du manager, publiée uniquement sur `127.0.0.1:2375`.
- **Registre interne** `registry:5000`, joignable par les 3 nœuds. Sans lui, un nœud qui n'a pas construit l'image ne pourrait pas la récupérer.
- **Le reverse proxy est joignable par trois nœuds** : `127.0.0.1:80` par `node1`, `:8081` par `node2` et `:8082` par `node3`. La boutique reste ainsi accessible quand un nœud est arrêté.

### Risques acceptés (propres au lab)
- `privileged: true` est obligatoire pour faire tourner Docker dans Docker. Un conteneur privilégié a un accès quasi total à la machine qui l'héberge.
- L'API Docker du manager est en clair, sans TLS ni authentification, mais n'est ouverte que sur `127.0.0.1`.
- Le registre est en HTTP (`--insecure-registry`).

### Utilisation
```bash
./infra/lab/up.sh                         # démarrer et former le Swarm
docker --context lastpair-lab node ls     # état du cluster
./infra/lab/images.sh 1.0.0               # construire et pousser les images
./infra/lab/down.sh                       # arrêter (--purge pour tout supprimer)
```

### Résultat (vérifié)
- `docker node ls` montre 3 nœuds `Ready` : `node1` est `Leader`, `node2` et `node3` sont `Reachable`.
- Une deuxième exécution de `up.sh` ne change rien (« déjà manager », « déjà dans le Swarm »).
- `images.sh` construit et pousse les deux images. `node3` récupère l'image backend depuis le registre et la lance avec `uid=1000(node)`.
- Réseau overlay et routing mesh : un service temporaire de 3 répliques s'est placé sur les 3 nœuds, et `/healthz` répondait **200** sur les ports 80, 8081 et 8082. Le service a été supprimé ensuite.

---

## Étape 4 — La stack et le premier déploiement de la production (S1, S4, S5)

### Objectif
Déployer la production complète à la main sur le lab, avec un fichier de stack simple et réutilisable pour les previews. Déployer seulement le front et l'API ne suffit pas : sans base, Redis, worker et migrations, la boutique ne fonctionne pas.

### Ce qui a été fait — `infra/`
| Fichier | Rôle |
|---|---|
| `proxy.yml` | Traefik v3.6, reverse proxy **unique** pour tout le cluster, publié sur le port 80. Il route selon le nom d'hôte grâce aux labels des services. |
| `stack.yml` | La stack LastPair, **la même pour tous les environnements**, paramétrée par `APP_ENV`, `VERSION`, `HOST` et `DB_NODE`. |
| `deploy.sh <env> <version> <host>` | Crée le réseau `proxy`, déploie le proxy, génère les secrets de l'environnement s'ils n'existent pas, puis déploie la stack. Peut être relancé sans effet de bord. |

Les services de la stack :
| Service | Détail |
|---|---|
| `db` | `postgres:17-alpine`, volume `db-data`, épinglé sur `DB_NODE` (node1 par défaut) |
| `redis` | `redis:7-alpine`, mot de passe lu dans un secret |
| `migrate` | Image backend, job unique (`replicated-job`) : migrations puis seed |
| `api` | 2 répliques |
| `worker` | 1 réplique, healthcheck désactivé |
| `front` | 2 répliques, seul service relié au proxy |

### Choix et justifications
- **Isolation entre environnements** : chaque stack a son réseau `backend` (overlay `internal`), son volume et ses secrets, préfixés par le nom de l'environnement (`prod_db_password`…). Seul le front rejoint le réseau `proxy`, partagé par tous.
- **Secrets** générés au hasard par `deploy.sh` au premier déploiement. Ils ne sont jamais dans Git, et l'application les lit avec les variables `*_FILE`.
- **Mise à jour sans interruption** : une réplique à la fois, `order: start-first` (la nouvelle démarre avant l'arrêt de l'ancienne) et `failure_action: rollback` (retour automatique à la version précédente si le healthcheck échoue).
- **Base épinglée sur un nœud** : son volume est local à ce nœud. Si Swarm relançait la base ailleurs, elle repartirait vide.
- **Limites de ressources** sur chaque service, pour qu'une preview n'affame pas la production.

### Utilisation
```bash
./infra/lab/images.sh 1.0.0
LOAD_TEST=true ./infra/deploy.sh prod 1.0.0 app.localhost
docker --context lastpair-lab stack services lastpair-prod
```

### Résultat (vérifié)
- Tous les services ont convergé : `api 2/2`, `front 2/2`, `db 1/1`, `redis 1/1`, `worker 1/1`, `migrate 1/1 completed`, `proxy_traefik 1/1`.
- Les répliques de l'API et du front sont réparties sur `node2` et `node3`.
- `http://app.localhost/api/version` répond `{"env":"prod","version":"1.0.0",…}`, et la réplique qui répond change d'un appel à l'autre : la charge est répartie.
- Le front répond 200, et `/api/drops` renvoie les drops du seed : la base et les migrations fonctionnent.
- La boutique répond aussi par `node2` (port 8081) : le routing mesh fonctionne.
- **Rush de 300 acheteurs sur 50 paires** : 50 payées, 0 restante, audit `consistent: true`, **« OK: no overselling »**. Le worker et Redis fonctionnent.

### Limites connues
- Le job `migrate` démarre **en même temps** que les nouvelles répliques de l'API, pas strictement avant. Le sujet exige qu'il passe avant : à corriger dans `deploy.sh`, en lançant les migrations et en attendant leur fin avant de mettre à jour l'API.
- La base et Redis sont sur `node1` : si `node1` s'arrête, la boutique est indisponible jusqu'à son retour. À documenter dans le runbook.
- Traefik accède au socket Docker du manager. Même en lecture seule, c'est un accès sensible, à expliquer en S5.
- `LOAD_TEST=true` est activé sur la production pour la démo du rush. À désactiver hors démo.

---

## Prochaines étapes
- [x] Fichier de stack paramétré par environnement.
- [x] Reverse proxy unique (`app.localhost`, `pr-<n>.localhost`).
- [x] Premier déploiement de la production à la main sur le lab.
- [ ] Une preview à côté (`./infra/deploy.sh pr-1 1.0.0 pr-1.localhost`) et script de suppression.
- [ ] Migrations jouées avant la mise à jour de l'API.
- [ ] Scripts « créer » et « supprimer » une preview.
- [ ] CI GitHub Actions (lint, tests, build, scan, preview, URL en commentaire de la PR).
