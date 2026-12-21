# Plateforme de données sur csrv — guide pas à pas

> Projet vitrine n°4 de l'objectif ingénieur IA : héberger soi-même un « mini-Supabase » pour 10 à 20 applis.
> Les valeurs entre chevrons (`<IP_PUBLIQUE>`, `<domaine>`) sont à remplacer par les tiennes : le dépôt est public.
> Tu tapes les commandes toi-même. Chaque étape dit **ce que tu fais**, **pourquoi**, et **comment vérifier**.
> Squadd et StrataQuest restent pour l'instant sur Supabase cloud : leur migration fait l'objet de la phase 8.

## Vue d'ensemble

```
Internet ──► Caddy (HTTPS, :443) ──► appli1-auth / appli1-api ─┐
                                 ──► appli2-auth / appli2-api ─┼──► Postgres (1 seul, 1 base par appli, pgvector)
                                                               │
                                 toutes les 20 min : pg_dump ──┴──► asrv  (+ 2e destination plus tard)
```

| Phase | Contenu | Statut |
|---|---|---|
| 0 | Préparer : DNS, ports, dossier Git, Docker sans sudo | ✅ terminée |
| 1 | Postgres partagé (avec pgvector) | en cours |
| 2 | Caddy : adresses en HTTPS | plan |
| 3 | Première appli : Auth (GoTrue) + API (PostgREST) + script « nouvelle appli » | plan |
| 4 | Sauvegarde toutes les 20 min vers asrv + test de restauration | plan |
| 5 | Deuxième destination de sauvegarde, chiffrée | plan (serveur à choisir) |
| 6 | Durcissement et supervision (alertes si une sauvegarde échoue) | plan |
| 7 | Interface d'admin (Studio ou pgAdmin) par tunnel SSH | plan |
| 8 | Migration de Squadd et StrataQuest | plus tard |
| 9 | Plan de reprise : faire tourner la plateforme sur le Mac si csrv tombe, puis revenir | plan |

Règle d'or : **Postgres n'est jamais exposé sur Internet.** Seul Caddy (ports 80 et 443) l'est.

---

## Phase 0 — Préparer csrv ✅ terminée le 21/12/2026

**Objectif :** rendre la VM prête à héberger la plateforme. Docker doit être utilisable, la configuration versionnée dans un dépôt public sans aucun secret, les adresses web doivent pointer vers la VM et les deux pare-feux doivent laisser passer le trafic web.

**Bilan :**

| Étape | Ce qui a été fait | Résultat |
|---|---|---|
| 0.1 | Connexion SSH à csrv (utilisateur `opc`) | ✅ |
| 0.2 | Vérification de Docker Compose | ✅ v5.8.0 déjà installé |
| 0.3 | `opc` ajouté au groupe `docker` | ✅ `docker ps` fonctionne sans `sudo` |
| 0.4 | `/srv/plateforme` créé, `git init`, branche `main`, `.gitignore` | ✅ |
| 0.5 | DNS joker `*.csrv` → IP de csrv, avec un TTL de 300 s | ✅ tout sous-domaine répond |
| 0.6 | Ports 80 et 443 ouverts chez Oracle **et** dans firewalld | ✅ `dhcpv6-client http https ssh` |
| 0.7 | gitleaks et hook pre-commit, `.env.example`, dépôt public, clé de déploiement, `origin` | ✅ fuite de test bloquée, authentification GitHub OK |

**Glossaire express :**
- **`opc`** : l'utilisateur créé par défaut sur les VM Oracle Linux (le nom vient d'*Oracle Public Cloud*). Ce n'est pas root, mais il peut utiliser `sudo`.
- **Docker / Compose** : Docker fait tourner chaque service dans un conteneur isolé. Compose décrit tous les services dans un seul fichier (`compose.yaml`) et les lance avec une seule commande.
- **DNS, enregistrement A** : l'annuaire d'Internet, qui fait correspondre un nom à une IP. Le **joker** `*` couvre tous les sous-domaines d'un coup. Le **TTL** est la durée pendant laquelle les autres serveurs gardent la réponse en mémoire : 300 s permet de basculer vite en cas de panne.
- **Pare-feu** : il filtre le trafic entrant. Ici, il y en a deux en série : la *Security List* d'Oracle (au niveau du réseau) et *firewalld* (dans la VM).
- **gitleaks** : un scanner qui détecte les secrets (clés, jetons, mots de passe) dans le code.
- **Hook pre-commit** : un script que Git exécute avant chaque commit. S'il échoue, le commit est annulé.
- **Clé de déploiement** : une clé SSH liée à **un seul dépôt**. Si elle est volée, elle ne donne accès à rien d'autre sur ton compte GitHub.

### 0.1 Se connecter
```bash
ssh csrv
```
L'alias `csrv` est défini dans `~/.ssh/config` sur le Mac (hôte, utilisateur `opc`, clé).

### 0.2 Vérifier Docker Compose
```bash
docker compose version
```
✅ Obtenu : `Docker Compose version v5.8.0`. Si la commande est introuvable : `sudo dnf install -y docker-compose-plugin`.

### 0.3 Utiliser Docker sans `sudo`
**Pourquoi :** pour ne pas taper `sudo` devant chaque commande Docker, et pour que les scripts de la plateforme tournent sous `opc`.
```bash
sudo usermod -aG docker opc
```
L'ajout à un groupe n'est pris en compte qu'à la connexion suivante. Il faut donc se déconnecter, puis se reconnecter :
```bash
exit
```
```bash
ssh csrv
```
```bash
docker ps
```
✅ Obtenu : la liste des conteneurs (`minikube`) s'affiche sans `sudo`.
⚠️ Être dans le groupe `docker` revient en pratique à être root. C'est acceptable sur une VM où tu es le seul utilisateur.

### 0.4 Créer le dossier du projet, versionné avec Git
**Pourquoi :** toute la plateforme (compose, Caddyfile, scripts) doit pouvoir être reconstruite ailleurs avec un `git clone`. C'est le principe de l'*infrastructure as code*, et c'est la base du plan de reprise de la phase 9.
```bash
sudo mkdir -p /srv/plateforme && sudo chown opc:opc /srv/plateforme
```
`/srv` est le dossier prévu par Linux pour les données servies par la machine. `chown` en donne la propriété à `opc`.
```bash
cd /srv/plateforme && git init
```
```bash
git branch -m main && git config --global init.defaultBranch main
```
Git crée `master` par défaut. On utilise `main`, la convention actuelle de GitHub.
```bash
git config --global user.name "xd4fyi" && git config --global user.email "xd4fyi@users.noreply.github.com"
```
Ces commandes indiquent qui signe les commits. L'adresse *noreply* de GitHub évite de publier ton vrai mail dans un dépôt public.
```bash
printf '.env\n*.env\n!.env.example\nbackups/\n*.dump\n*.key\n*.pem\nid_*\n' > .gitignore
```
Le `.gitignore` liste ce que Git ne doit **jamais** suivre : les secrets (`.env`), les sauvegardes, les dumps et les clés. `!.env.example` est une exception : ce modèle vide, lui, doit être versionné.

### 0.5 DNS (chez OVH)
**Pourquoi :** chaque appli aura ses propres adresses, par exemple `monappli-api.csrv.<domaine>`. Avec un joker, on n'a plus jamais à toucher au DNS pour ajouter une appli.

OVH Manager → **Web Cloud** → **Noms de domaine** → le domaine → **Zone DNS** → **Ajouter une entrée** :
- Type **A**
- Sous-domaine `*.csrv`
- TTL personnalisé `300`
- Cible : l'IP publique de csrv

Vérification depuis le Mac :
```bash
dig +short test.csrv.<domaine>
```
✅ Obtenu : l'IP de csrv, pour `test.` comme pour `abc.`. Le joker fonctionne.

### 0.6 Ouvrir les ports 80 et 443
**Pourquoi :** Caddy (phase 2) écoutera sur 80 (HTTP, nécessaire pour obtenir les certificats Let's Encrypt) et sur 443 (HTTPS). Le trafic traverse **deux pare-feux en série**, et il faut ouvrir les deux.

**1. Oracle Cloud**, au niveau du réseau. Dans la console : Mise en réseau → Réseaux cloud virtuels → le VCN → Listes de sécurité → Default → **Ajouter des règles entrantes** :
- Type de source `CIDR`, CIDR source `0.0.0.0/0` (tout Internet)
- Protocole `TCP`, ports de destination `80,443`
- *Sans conservation de statut* : **désactivé**. La règle reste donc *avec* conservation de statut, ce qui veut dire que les réponses sortent automatiquement.
- Après l'enregistrement, vérifier que la liste affiche bien 80 et 443, et non « Tous ».

**2. firewalld**, dans la VM :
```bash
sudo firewall-cmd --permanent --add-service=http --add-service=https && sudo firewall-cmd --reload
```
`--permanent` écrit la règle pour qu'elle survive à un redémarrage. `--reload` l'applique immédiatement.
```bash
sudo firewall-cmd --list-services
```
✅ Obtenu : `dhcpv6-client http https ssh`. Le port 25565 (Minecraft) reste ouvert volontairement.

À ce stade, rien n'écoute encore sur 80 et 443. Ce sera le rôle de Caddy.

### 0.7 Dépôt GitHub public sécurisé
**Règle :** le dépôt est **public** (vitrine pour le portfolio). Il ne contient donc **aucun secret, aucune IP, aucun domaine réel**. Tout ce qui t'est propre va dans `.env`, et la configuration n'y fait référence que par des variables, comme `{$DOMAINE}` ou `${POSTGRES_PASSWORD}`.

Trois filets de sécurité successifs :
1. **`.gitignore`** : les fichiers sensibles ne sont jamais suivis par Git.
2. **gitleaks en pre-commit** : un secret écrit par erreur dans un fichier suivi bloque le commit.
3. **Push protection de GitHub** : en dernier recours, GitHub refuse le push.

**a) Installer gitleaks** (binaire officiel, version ARM64 parce que csrv est en ARM). Prends le numéro de la dernière version sur https://github.com/gitleaks/gitleaks/releases et remplace `X.Y.Z` :
```bash
V=X.Y.Z && curl -sSL -o /tmp/gl.tgz https://github.com/gitleaks/gitleaks/releases/download/v$V/gitleaks_${V}_linux_arm64.tar.gz && tar -xzf /tmp/gl.tgz -C /tmp gitleaks && sudo install /tmp/gitleaks /usr/local/bin/ && gitleaks version
```

**b) Le hook pre-commit** :
```bash
cd /srv/plateforme && printf '#!/bin/sh\nexec gitleaks git --pre-commit --staged --redact -v\n' > .git/hooks/pre-commit && chmod +x .git/hooks/pre-commit
```
`--staged` analyse ce qui va être commité. `--redact` masque la valeur du secret dans l'affichage.

**Test** : on crée un faux jeton GitHub aléatoire, on vérifie que le commit est **refusé**, puis on nettoie.
```bash
echo "token = ghp_$(openssl rand -hex 18)" > fuite.txt && git add fuite.txt && git commit -m test; git rm --cached -q fuite.txt; rm fuite.txt
```
✅ Obtenu : `RuleID: github-pat`, puis `leaks found: 1`, et aucun commit créé.

⚠️ **Leçon apprise :** le premier test avait utilisé la clé d'exemple de la documentation AWS (elle contient `EXAMPLE`). gitleaks l'ignore **exprès**, et le commit était passé. Il a été annulé avec `git update-ref -d HEAD`, ce qui n'est possible sans dégât que parce que c'était le tout premier commit et que rien n'avait été poussé. Morale : un test de sécurité doit d'abord prouver qu'il **peut échouer**.

Ne jamais contourner un blocage (pas de `--no-verify`). Si gitleaks bloque, c'est le fichier qu'il faut corriger.

**c) `.env.example`** : la liste des variables, avec des valeurs vides. C'est ce que tu copieras en `.env` lors d'une reprise, et ce qu'un lecteur du dépôt remplira pour son propre usage.
```bash
printf 'POSTGRES_PASSWORD=\nDOMAINE=\nIP_PUBLIQUE=\n' > .env.example
```

**d) Créer le dépôt sur GitHub** : `xd4fyi/plateforme-csrv`, **Public**, sans README, sans `.gitignore` (on a déjà le nôtre), sans licence, avec SHA-1. Puis Settings → Advanced Security / Code security : **Secret scanning** et **Push protection** activés.

**e) Clé de déploiement** : une clé propre à csrv, qui ne peut écrire **que** dans ce dépôt.
```bash
ssh-keygen -t ed25519 -f ~/.ssh/github_plateforme -N "" -C csrv-plateforme && cat ~/.ssh/github_plateforme.pub
```
Colle la clé publique (`ssh-ed25519 …`) dans le dépôt → Settings → Deploy keys → *Add deploy key*, avec le titre `csrv` et **Allow write access** coché.

L'**alias SSH** `github-plateforme` associe cette clé à ce dépôt **sans changer** la configuration de `github.com`, ce qui laisse intacts les autres dépôts présents sur csrv (comme `kactus-iac`) :
```bash
printf 'Host github-plateforme\n  HostName github.com\n  User git\n  IdentityFile ~/.ssh/github_plateforme\n  IdentitiesOnly yes\n' >> ~/.ssh/config && chmod 600 ~/.ssh/config && ssh -T github-plateforme
```
✅ Obtenu : `Hi xd4fyi/plateforme-csrv! You've successfully authenticated, but GitHub does not provide shell access.` C'est normal : GitHub n'offre pas de shell, l'authentification a réussi.
```bash
git remote add origin github-plateforme:xd4fyi/plateforme-csrv.git && git remote -v
```
✅ Obtenu : `origin` en *fetch* et en *push*.

**f) Premier commit et premier push** : à la fin de la phase 1 (voir 1.6).

**g) Plus tard (phase 6)** : GitHub Actions relancera gitleaks à chaque push, comme filet supplémentaire.

---

## Phase 1 — Postgres partagé

**Ce que tu installes :** un seul serveur Postgres 17 avec l'extension **pgvector**, qui servira pour le RAG du projet n°1. Chaque appli aura sa propre base dans ce serveur.

### 1.1 Générer le mot de passe administrateur
```bash
cd /srv/plateforme && echo "POSTGRES_PASSWORD=$(openssl rand -hex 32)" > .env && chmod 600 .env
```
**Pourquoi :** le mot de passe est aléatoire, n'est lisible que par toi (`600`) et ne va pas dans Git.

### 1.2 Écrire le fichier `compose.yaml`
```bash
nano compose.yaml
```
Colle ce contenu :
```yaml
name: plateforme

services:
  postgres:
    image: pgvector/pgvector:pg17
    container_name: postgres
    restart: unless-stopped
    environment:
      POSTGRES_PASSWORD: ${POSTGRES_PASSWORD}
    command: ["postgres", "-c", "shared_buffers=512MB", "-c", "max_connections=200"]
    volumes:
      - pgdata:/var/lib/postgresql/data
    networks: [plateforme]
    healthcheck:
      test: ["CMD-SHELL", "pg_isready -U postgres"]
      interval: 10s
      retries: 5
    # Pas de section "ports" : Postgres n'est joignable que par les conteneurs du réseau "plateforme".

volumes:
  pgdata:

networks:
  plateforme:
    name: plateforme
```
Ce que fait chaque ligne :
- `restart: unless-stopped` : Postgres redémarre tout seul après un plantage ou un redémarrage de la VM.
- `pgdata` : un volume Docker où vivent les données. Elles survivent à la suppression du conteneur.
- `shared_buffers=512MB` : la mémoire cache de Postgres, dimensionnée pour une machine de 12 Go qui fait tourner d'autres services.
- `max_connections=200` : chaque appli ouvrira plusieurs connexions, et il y aura jusqu'à 20 applis.
- `healthcheck` : Docker sait si Postgres est réellement prêt, pas seulement si le conteneur est démarré.

### 1.3 Démarrer
```bash
docker compose up -d
```
```bash
docker compose ps
```
✅ La colonne STATUS affiche `Up … (healthy)` après une dizaine de secondes. En cas de problème : `docker compose logs postgres`.

### 1.4 Tester : créer une base et pgvector
On lance chaque requête **depuis le shell** avec `-c`, sans entrer dans la console `psql`. C'est plus fiable à copier-coller, et c'est ainsi que les scripts parleront à Postgres.
```bash
docker exec postgres psql -U postgres -c "CREATE DATABASE test_plateforme;"
```
```bash
docker exec postgres psql -U postgres -d test_plateforme -c "CREATE EXTENSION vector;"
```
```bash
docker exec postgres psql -U postgres -d test_plateforme -c "SELECT '[1,2,3]'::vector <-> '[1,2,4]'::vector AS distance;"
```
```bash
docker exec postgres psql -U postgres -c "\l"
```
✅ Résultats attendus : `CREATE DATABASE`, `CREATE EXTENSION`, `distance = 1`, et `test_plateforme` dans la liste.

⚠️ **Leçon apprise :** ne pas coller plusieurs lignes d'un coup dans la console interactive `psql`. Une commande interne comme `\c` prend **tout le reste de la ligne** comme arguments : le texte qui suivait a été lu comme des paramètres de connexion, et `vector` a été pris pour un numéro de port.

### 1.5 Vérifier que Postgres n'est PAS exposé
```bash
sudo ss -tlnp | grep 5432 || echo "OK : 5432 n'écoute pas sur l'hôte"
```

### 1.6 Faire le premier commit
```bash
git add compose.yaml .gitignore .env.example GUIDE.md && git commit -m "Phase 1 : Postgres partagé avec pgvector"
```
```bash
git push -u origin main
```

Phase 1 terminée. Note dans `journal.md` ce que tu as appris et les problèmes rencontrés. Ce journal servira de matière pour la fiche du projet sur wdowiak.fr.

---

## Phases suivantes (le détail viendra au fur et à mesure)

**Phase 2 — Caddy.** Un conteneur Caddy dans le même réseau, et un `Caddyfile` avec une entrée par appli. Les certificats HTTPS sont automatiques (Let's Encrypt). Test avec une page « hello ».

**Phase 3 — Première appli.** Pour chaque appli : une base, un rôle Postgres qui ne voit que cette base, un secret JWT propre, un conteneur **GoTrue** (`/auth/v1`) et un conteneur **PostgREST** (`/rest/v1`), puis le calcul des clés `anon` et `service_role`. Test avec `supabase-js` depuis ton Mac. Tout cela sera ensuite automatisé dans un script `nouvelle-appli.sh <nom>`.

**Phase 4 — Sauvegarde toutes les 20 minutes vers asrv.**
- Sur asrv (Ubuntu, 35 Go libres) : un utilisateur dédié `backup` et une clé SSH qui **ne peut faire que du rsync** dans son dossier, rien d'autre.
- Sur csrv : un script qui lance `pg_dump -Fc` sur chaque base, puis `pg_dumpall --globals-only` pour les rôles, compresse le tout, l'envoie par rsync et nettoie les anciennes copies.
- Un **timer systemd** déclenche le script toutes les 20 minutes. Il est plus fiable que cron et ses logs sont lisibles avec `journalctl`.
- Rétention proposée : toutes les sauvegardes des dernières 24 h (72), puis une par jour pendant 14 jours.
- **Test de restauration obligatoire.** Une sauvegarde jamais restaurée n'est pas une sauvegarde.
- Plus tard, en option : pgBackRest ou WAL-G pour revenir à la seconde près (PITR).

**Phase 5 — Deuxième destination.** Options, de la meilleure à la moins bonne :
1. **Hetzner Storage Box** (environ 4 €/mois, en Allemagne) ou **Backblaze B2** (10 Go gratuits), via `rclone`. C'est un autre fournisseur et un autre pays : le vrai « hors site ».
2. **Oracle Object Storage** (gratuit jusqu'à 20 Go), mais c'est le même fournisseur que csrv.
3. **bsrv** : gratuit, mais probablement chez le même hébergeur qu'asrv, et injoignable le 20/12.

Avec B2 : ajouter une **règle de cycle de vie « ne garder que la dernière version »** sur le bucket. Sinon, les fichiers supprimés restent en versions cachées et continuent de compter dans les 10 Go.
Dans tous les cas, **chiffrement avant envoi** avec `age`, pour que l'hébergeur ne puisse pas lire tes données.

**Phase 6 — Durcissement et supervision.** fail2ban, mises à jour automatiques de sécurité, alerte (mail ou Telegram) si une sauvegarde échoue ou si le disque dépasse 80 %. Cette phase se branche sur le projet n°2 (le rapport matinal sur les serveurs).

**Phase 7 — Admin.** Studio ou pgAdmin, accessible uniquement par tunnel SSH, jamais en public.

**Phase 8 — Migration.** Squadd et StrataQuest passent de Supabase cloud à csrv (`pg_dump`, puis restauration, puis bascule des URL et des clés). Cela libère les deux places gratuites de Supabase.

**Phase 9 — Plan de reprise sur le Mac.** Le Mac est en ARM comme csrv, donc les mêmes images tournent sans modification.
- À préparer dès maintenant : les `.env` (les secrets) sauvegardés dans le gestionnaire de mots de passe, et un TTL DNS court (300 s).
- Bascule : Docker (OrbStack ou Docker Desktop), `git clone` du dépôt, remise en place des `.env`, restauration de la dernière sauvegarde, `docker compose up -d`, puis **Cloudflare Tunnel** pour rendre le Mac joignable sans ouvrir de port sur la box. Il faut désactiver la mise en veille du Mac.
- Retour sur csrv : couper le Mac, **sauvegarder depuis le Mac**, restaurer sur csrv, rebasculer le DNS. Les deux ne doivent jamais tourner en même temps.
- Script `reprise.sh`, et **un exercice de bascule à blanc** pour mesurer le temps réel.
