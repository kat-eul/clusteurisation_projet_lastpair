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

## Étape 5 — Une seconde copie à côté de la production (S1, S5)

### Objectif
Déployer à la main une seconde copie (`pr-1`) sur le même cluster. Ce qui entre en conflit avec la production montre ce qu'il faut paramétrer.

### Ce qui a été fait
- Reconstruction du lab de zéro après un `down.sh --purge` : `up.sh`, `images.sh 1.0.0`, puis `deploy.sh prod` et `deploy.sh pr-1`. Tout est reparti sans intervention manuelle (S6).
- Déploiement de la copie : `./infra/deploy.sh pr-1 1.0.0 pr-1.localhost`.

### Conflits rencontrés et paramétrage
| Élément | Risque de conflit | Solution |
|---|---|---|
| Nom de la stack | Écraser la production | `lastpair-<env>` |
| Volumes, réseau `backend` | Base partagée | Préfixés automatiquement par le nom de la stack |
| Secrets | Mot de passe partagé | Noms `<env>_db_password`…, générés pour chaque environnement |
| Nom d'hôte | Même URL | Paramètre `HOST` |
| **Routeur Traefik** | **Conflit réel** : les deux environnements répondaient 404 | Voir ci-dessous |

**Le bug trouvé.** `docker stack deploy` ne remplace les variables que dans les **valeurs** YAML, jamais dans les **clés**. Le label `traefik.http.routers.${APP_ENV}.rule:` gardait donc littéralement le nom `${APP_ENV}` dans les deux stacks. Traefik a refusé ce routeur défini deux fois (« Router defined multiple times »). Avec la production seule, le problème était invisible.
**Correctif** : labels écrits en liste (`- "traefik.http.routers.${APP_ENV}.rule=…"`), où la clé fait partie de la valeur.

### Résultat (vérifié)
- `http://app.localhost/api/version` répond `"env":"prod"` et `http://pr-1.localhost/api/version` répond `"env":"pr-1"`.
- Volumes distincts : `lastpair-prod_db-data` et `lastpair-pr-1_db-data`. Secrets distincts : `prod_*` et `pr-1_*`.
- **Preuve d'isolation**, depuis un conteneur de l'API de `pr-1` :
  - `db:5432` est joignable, mais c'est la base de **pr-1** ;
  - `lastpair-prod_db` est **introuvable** (`ENOTFOUND`) ;
  - `tasks.lastpair-prod_db` donne un délai dépassé.
  La preview n'est pas sur le réseau `backend` de la production, donc elle ne peut pas joindre sa base.
- **Suppression complète** de `pr-1` : stack, réseau, volumes sur les 3 nœuds et secrets. La production répond toujours (200).

### Limites
- `docker stack rm` ne supprime ni les volumes ni les secrets : sans étape supplémentaire, ils resteraient sur le cluster. C'est le rôle de `destroy.sh`, à l'étape 6.

---

## Étape 6 — Le script de suppression d'une preview (S3)

### Objectif
À la fermeture d'une PR, la preview doit disparaître : services, réseaux, secrets, configs **et volumes, sur tous les nœuds**. Le script doit pouvoir être relancé sans rien casser.

### Ce qui a été fait — `infra/destroy.sh <env>`
1. **Garde-fou** : refuse `prod` et `production`.
2. **Services et réseaux** : `docker stack rm --detach=false`, qui attend la fin de la suppression. Si la stack n'existe plus, cette étape est sautée.
3. **Secrets** `<env>_*` et **configs** portant le label de la stack.
4. **Volumes sur tous les nœuds** : un service `global-job` (`docker:29-cli`) s'exécute **une fois sur chaque nœud**, par le socket Docker du nœud. Il supprime les volumes portant le label `com.docker.stack.namespace=<stack>` et réessaie pendant 60 s si un conteneur en cours d'arrêt les utilise encore. Le job est supprimé ensuite, et le script échoue si un nœud n'a pas pu nettoyer.

**Pourquoi un global-job** : un volume est local au nœud qui l'a créé, et le manager ne peut pas le supprimer à distance. Le global-job fonctionne sur n'importe quel Swarm, sans accès SSH aux nœuds et sans dépendre du lab.

### Résultat (vérifié)
- 1er passage sur `pr-1` : services, réseau, 3 secrets et volumes supprimés, code de sortie 0.
- 2e passage : « déjà supprimés », code de sortie 0. Le script est bien rejouable.
- `./infra/destroy.sh prod` est refusé, avec le code de sortie 1.
- Sur les 3 nœuds, plus aucun volume ni réseau `pr-1`, aucun service `cleanup-*` restant. La production répond toujours (200).

### Limites
- Le global-job monte le socket Docker de chaque nœud : il a donc un accès total au nœud pendant quelques secondes. Ce risque est accepté parce que le job n'exécute qu'une commande fixe, depuis une image officielle. À mentionner en S5.
- L'image `docker:29-cli` est téléchargée depuis Docker Hub par chaque nœud : il faut un accès à Internet, ou la copier dans le registre du lab.
- Les volumes **anonymes** (comme `/data` de Redis) ne portent pas le label de la stack. Swarm les supprime avec leur conteneur, ce qui a été vérifié : il n'en reste aucun pour `pr-1`.

---

## Étape 7 — Le runner GitHub Actions dans le lab (S3, S6)

### Objectif
Les jobs de déploiement (`pr.yml`, `release.yml`, `pr-closed.yml`) ont besoin d'atteindre le cluster : ils tournent sur un runner auto-hébergé portant le label `lastpair-lab`. Ce runner doit faire partie du lab, se recréer avec lui et fonctionner sur n'importe quel poste (Windows, Mac, Linux).

### Ce qui a été fait — `infra/lab/`
| Fichier | Rôle |
|---|---|
| `runner/Dockerfile` | Image officielle `ghcr.io/actions/actions-runner:2.338.2` (Ubuntu 24.04, git, curl, client Docker + buildx), utilisateur `runner` non root |
| `runner/entrypoint.sh` | Crée le contexte `lastpair-lab` vers l'API de `node1`, enregistre le runner au premier démarrage, puis attend les jobs |
| `runner.sh` | Construit et démarre le runner. Première fois : `RUNNER_TOKEN=<jeton> ./runner.sh`. Ensuite : sans jeton |
| `compose.yml` | Service `runner` (profil `runner`), IP fixe `172.30.0.7` dans le réseau du lab |
| `up.sh` / `down.sh` | `up.sh` relance le runner s'il est déjà enregistré ; `down.sh` l'arrête aussi |

### Choix et justifications
- **Un conteneur plutôt qu'un runner installé sur le poste** : même environnement Linux et même `bash` sur tous les postes, et le runner se recrée avec le lab. Le runner Windows installé à la main (`actions-runner/`) est abandonné, et ce dossier est ignoré par Git car il contient des identifiants.
- **Pas de Docker dans le runner** : il pilote le Swarm par l'API de `node1` (`tcp://node1:2375`) à travers un contexte nommé `lastpair-lab`, comme le poste. Les scripts `create.sh` (qui enchaîne `images.sh`, `scan.sh` et `deploy.sh`) et `destroy.sh` fonctionnent donc sans modification, sur le runner comme sur le poste.
- **`PROXY_URL=http://node1`** : vu de l'intérieur du lab, le proxy n'est pas sur `127.0.0.1`. `deploy.sh` vérifie ainsi la version servie à travers le proxy.
- **Enregistrement conservé dans un volume** (`lastpair-lab_runner`) : le jeton d'enregistrement (valable 1 h) n'est demandé qu'une fois. Il est retiré de l'environnement avant le lancement des jobs.
- **Nom propre au poste** (`lastpair-lab-<machine>`) : deux membres de l'équipe ne remplacent pas le runner l'un de l'autre.

### Utilisation
```bash
RUNNER_TOKEN=<jeton> ./infra/lab/up.sh     # première fois : lab + enregistrement du runner
./infra/lab/up.sh                          # ensuite
docker compose -f infra/lab/compose.yml --profile runner logs -f runner   # jobs reçus
```
Jeton : sur GitHub, Settings > Actions > Runners > New self-hosted runner (valeur après `--token`).

### Résultat (vérifié)
- Le runner est en ligne (« Listening for Jobs ») et, depuis son conteneur, `node ls` montre les 3 nœuds du Swarm.
- Sans jeton ni enregistrement, `runner.sh --optional` (appelé par `up.sh`) affiche la marche à suivre sans faire échouer `up.sh`.
- **PR n° 4** : le job `build, scan, preview` a tourné sur ce runner (`infra/create.sh pr-4 …`) et s'est terminé en `Succeeded` (images, scan Trivy, déploiement).
- La stack `lastpair-pr-4` tourne (`api`, `db`, `front`, `redis`, `worker` en `1/1`), et `http://pr-4.localhost/api/version` répond `{"env":"pr-4","version":"pr-4-03c5188",…}`.

### Limites
- Le runner a la main sur tout le cluster (API Docker du manager). Seules les PR du dépôt l'atteignent, pas celles des forks (condition dans les workflows). À mentionner en S5.
- Il ne parle qu'à `node1` : si `node1` est arrêté, aucun déploiement n'est possible, même si le Swarm tient.
- Un seul runner : les déploiements s'exécutent l'un après l'autre.
- Le jeton d'enregistrement reste lisible par `docker inspect` jusqu'à la recréation du conteneur (il expire après 1 h).
- `/api/version` affiche le commit `60cc98f` pour la version `pr-4-03c5188` : la version vient du dernier commit de la PR, mais `images.sh` lit le SHA du commit extrait par `actions/checkout`, qui est le commit de fusion de la PR avec `main`. À harmoniser.

---

## Prochaines étapes
- [x] Fichier de stack paramétré par environnement.
- [x] Reverse proxy unique (`app.localhost`, `pr-<n>.localhost`).
- [x] Premier déploiement de la production à la main sur le lab.
- [x] Une preview à côté (`./infra/deploy.sh pr-1 1.0.0 pr-1.localhost`).
- [x] Script de suppression d'une preview (`destroy.sh`).
- [ ] Migrations jouées avant la mise à jour de l'API.
- [x] Scripts « créer » et « supprimer » une preview : `infra/create.sh <env> [version]` (images, scan, déploiement) et `infra/destroy.sh <env>`.
- [x] Runner GitHub Actions auto-hébergé dans le lab (`infra/lab/runner.sh`).
- [ ] CI GitHub Actions (lint, tests, build, scan, preview, URL en commentaire de la PR) : la preview est déployée par le runner (PR n° 4) ; reste à vérifier le commentaire, `pr-closed` et `release`.
