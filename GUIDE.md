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
| 1 | Postgres partagé (avec pgvector) | ✅ terminée |
| 2 | Caddy : adresses en HTTPS | ✅ terminée |
| 3 | Première appli : Auth (GoTrue) + API (PostgREST) + script « nouvelle appli » | ✅ terminée |
| 4 | Sauvegarde toutes les 20 min vers asrv + test de restauration | ✅ terminée |
| 5 | Deuxième destination de sauvegarde, chiffrée (Backblaze B2) | reportée après les phases 6, 7 et 9 |
| 6 | Durcissement et supervision (alertes si une sauvegarde échoue) | ✅ terminée |
| 7 | Interface d'admin (DBeaver) par tunnel SSH | ✅ terminée |
| 8 | Migration de Squadd et StrataQuest | plus tard |
| 9 | Plan de reprise : faire tourner la plateforme sur le Mac si csrv tombe, puis revenir | en cours |
| 10 | Première vraie appli : le serveur du jeu Faux Frère, sans comptes | ✅ terminée |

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
- Valider avec le bouton **tout en bas du panneau**, puis vérifier que le tableau des règles d'entrée affiche bien une ligne `80` et une ligne `443`.

⚠️ **Leçon apprise :** la règle Oracle avait été remplie mais n'apparaissait pas dans la liste de sécurité, et l'étape avait été cochée trop vite. Symptôme en phase 2 : Caddy répondait sur la VM (`curl http://localhost`), mais expirait depuis Internet, et Let's Encrypt affichait `Timeout during connect (likely firewall problem)`. L'indice décisif : les compteurs du pare-feu de la VM étaient à **0 paquet**, donc le blocage était en amont. Morale : un port n'est ouvert que lorsqu'on l'a testé **depuis l'extérieur**.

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

**d) Créer le dépôt sur GitHub** : `xd4fyi/plateforme-csrv`, **Public**, sans README, sans `.gitignore` (on a déjà le nôtre), sans licence, avec SHA-1. Puis Settings → **Advanced Security** → section **Secret Protection**. C'est le nouveau nom de *Secret scanning* : elle est active quand le bouton affiche **Disable**. Vérifie aussi que **Push protection** est sur **On**.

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

## Phase 2 — Caddy : la porte d'entrée en HTTPS

**Objectif :** installer **Caddy**, le seul service exposé sur Internet (ports 80 et 443). Il reçoit toutes les requêtes, obtient **tout seul** un certificat HTTPS pour chaque adresse, puis transmet chaque requête au bon conteneur selon le sous-domaine demandé. C'est ce qu'on appelle un **reverse proxy**.

```
navigateur ──https://hello.csrv.<domaine>──► Caddy :443 ──► réponse « Bonjour »   (phase 2)
navigateur ──https://monappli-api.csrv.<domaine>──► Caddy ──► conteneurs de l'appli (phase 3)
```

**Glossaire express :**
- **Reverse proxy** : un intermédiaire placé devant tes services. Le visiteur ne parle qu'à lui, jamais directement à Postgres ni à l'API.
- **Certificat TLS / HTTPS** : il prouve au navigateur que le site est bien le tien et chiffre l'échange. Caddy l'obtient gratuitement auprès de **Let's Encrypt** et le renouvelle avant son expiration, tous les 90 jours.
- **Challenge HTTP-01** : pour prouver que tu contrôles le domaine, Let's Encrypt appelle `http://<adresse>/.well-known/…` sur le port **80**. C'est pour ça que le port 80 doit rester ouvert, même si tout le trafic final passe en HTTPS.
- **Snippet** : un bloc de configuration réutilisable, qu'on inclut avec `import`.

**Organisation choisie :** un `Caddyfile` principal, et **un fichier par appli** dans `caddy/sites/`. Ajouter une appli revient à déposer un fichier et à recharger Caddy, sans toucher au reste. C'est ce que fera le script `nouvelle-appli.sh` de la phase 3.

### 2.1 Ajouter le domaine dans `.env`
```bash
cd /srv/plateforme && echo "DOMAINE=csrv.<domaine>" >> .env && cat .env | cut -d= -f1
```
Remplace `<domaine>` par ton vrai domaine. Le `cut` n'affiche que les **noms** des variables, pas leurs valeurs. C'est une bonne habitude pour ne jamais afficher un secret à l'écran.
✅ Tu dois voir `POSTGRES_PASSWORD` et `DOMAINE`.

### 2.2 Créer les dossiers et le Caddyfile principal
```bash
mkdir -p caddy/sites && nano caddy/Caddyfile
```
Colle :
```caddy
# Options globales
{
	# Les certificats Let's Encrypt sont obtenus et renouvelés automatiquement.
	admin localhost:2019
}

# Snippet : en-têtes de sécurité communs à tous les sites
(securite) {
	header {
		Strict-Transport-Security "max-age=31536000; includeSubDomains"
		X-Content-Type-Options "nosniff"
		X-Frame-Options "DENY"
		Referrer-Policy "strict-origin-when-cross-origin"
		-Server
	}
}

# Snippet : journal d'accès au format JSON (lisible par une machine, utile en phase 6)
(journal) {
	log {
		output stdout
		format json
	}
}

# Un fichier par appli
import sites/*.caddy
```
Ce que fait chaque bloc :
- `admin localhost:2019` : l'API d'administration de Caddy n'écoute qu'à l'intérieur du conteneur. Elle sert au rechargement sans coupure.
- `Strict-Transport-Security` (HSTS) : demande au navigateur de n'utiliser **que** le HTTPS pour ce domaine pendant un an.
- `nosniff`, `DENY`, `Referrer-Policy` : des protections classiques du navigateur, contre l'interprétation de fichiers comme du code, l'intégration dans une iframe pirate et les fuites d'URL.
- `-Server` : supprime l'en-tête qui annonce « Caddy ». Inutile de dire à un attaquant ce qui tourne.

### 2.3 Créer le site de test `hello`
```bash
nano caddy/sites/hello.caddy
```
Colle :
```caddy
hello.{$DOMAINE} {
	import securite
	import journal
	respond "Bonjour depuis csrv : la plateforme répond en HTTPS." 200
}
```
`{$DOMAINE}` est remplacé par la valeur de `.env` au démarrage. **Le dépôt public ne contient donc jamais ton vrai domaine.**

### 2.4 Ajouter Caddy à `compose.yaml`
```bash
nano compose.yaml
```
Ajoute ce service **sous** `postgres:`, au même niveau d'indentation (2 espaces), avant la ligne `volumes:` du bas :
```yaml
  caddy:
    image: caddy:2
    container_name: caddy
    restart: unless-stopped
    ports:
      - "80:80"
      - "443:443"
    environment:
      DOMAINE: ${DOMAINE}
    volumes:
      - ./caddy/Caddyfile:/etc/caddy/Caddyfile:ro
      - ./caddy/sites:/etc/caddy/sites:ro
      - caddy_data:/data
      - caddy_config:/config
    networks: [plateforme]
```
Puis, dans la section `volumes:` du bas, ajoute deux lignes pour qu'elle ressemble à ceci :
```yaml
volumes:
  pgdata:
  caddy_data:
  caddy_config:
```
Ce que fait chaque ligne :
- `ports` : c'est le **seul** service qui publie des ports sur l'hôte. Postgres n'en publie aucun.
- `:ro` (read-only) : Caddy peut lire sa configuration mais pas la modifier.
- `caddy_data` : c'est là que sont stockés **les certificats**. Il ne faut pas le supprimer, car Let's Encrypt limite le nombre de certificats par semaine pour un même nom.
- `networks: [plateforme]` : Caddy pourra joindre les conteneurs des applis par leur nom (phase 3).

Vérifie que le fichier est valide :
```bash
docker compose config --quiet && echo "compose.yaml OK"
```

### 2.5 Démarrer Caddy
```bash
docker compose up -d && docker compose ps
```
✅ Tu dois voir `postgres` (healthy) et `caddy` (Up).
```bash
docker compose logs caddy | grep -iE "certificate obtained|error" | tail -5
```
✅ Après quelques secondes, une ligne `certificate obtained successfully` doit apparaître pour `hello.csrv…`.

### 2.6 Tester depuis le Mac
```bash
curl -sI https://hello.csrv.<domaine> | head -12
```
✅ Tu dois voir `HTTP/2 200`, ainsi que les en-têtes `strict-transport-security`, `x-content-type-options` et `x-frame-options`, et **pas** d'en-tête `server: Caddy`.
```bash
curl -s https://hello.csrv.<domaine>
```
✅ Tu dois voir `Bonjour depuis csrv…`.
```bash
curl -sI http://hello.csrv.<domaine> | head -3
```
✅ Tu dois voir `308 Permanent Redirect` vers `https://`. Caddy redirige le HTTP vers le HTTPS automatiquement.

✅ Obtenu le 22/12/2026 : `HTTP/2 200` avec les en-têtes de sécurité et sans en-tête `Server`, le message « Bonjour depuis csrv », et la redirection `308` vers HTTPS.

Ouvre aussi l'adresse dans ton navigateur : le cadenas doit indiquer un certificat émis par **Let's Encrypt**.

### 2.7 Apprendre à recharger sans coupure
Quand tu modifies un fichier de `caddy/`, on recharge la configuration **sans redémarrer** le conteneur. Les visiteurs ne voient aucune coupure.
```bash
docker compose exec caddy caddy validate --config /etc/caddy/Caddyfile && docker compose exec caddy caddy reload --config /etc/caddy/Caddyfile
```
`validate` vérifie d'abord la syntaxe. Si elle est fausse, le `reload` n'est pas lancé et l'ancienne configuration continue de tourner.

### 2.8 Commiter
```bash
git add compose.yaml caddy/ && git status && git commit -m "Phase 2 : Caddy, reverse proxy HTTPS avec site de test" && git push
```

**En cas de problème :**

| Symptôme | Cause probable |
|---|---|
| `curl` reste bloqué ou affiche `Connection refused` | La règle Oracle ou firewalld est manquante (étape 0.6) |
| Les logs affichent `challenge failed` ou `timeout` | Le port 80 est bloqué ou le DNS ne pointe pas sur csrv |
| Les logs affichent `rateLimited` | Trop d'essais : attendre, et **ne pas supprimer** `caddy_data` |
| Les logs affichent `permission denied` sur `/etc/caddy` | Étiquetage SELinux : ajouter `,z` après `:ro` sur les deux montages |
| Les logs affichent `unrecognized directive` | Une faute de frappe dans un `.caddy`, ou des espaces mélangés avec des tabulations |

---

## Phase 3 — Première appli : Auth + API ✅ terminée le 22/12/2026

**Bilan :**

| Vérification sur csrv | Résultat obtenu |
|---|---|
| Création de `demo` en une commande | ✅ Auth et API répondent en HTTPS depuis Internet |
| Alice, Bob et un anonyme envoient la même requête | ✅ Alice voit sa note, les deux autres reçoivent `[]` |
| Le compte de `demo` tente d'entrer dans la base `postgres` | ✅ `User does not have CONNECT privilege` |
| Inscription après fermeture | ✅ `signup_disabled` (code 422) |

**Objectif :** avec une seule commande, `./nouvelle-appli.sh demo`, obtenir l'équivalent d'un projet Supabase : une base, des comptes utilisateurs, une API REST et une adresse HTTPS.

```
supabase-js ──► https://demo-api.csrv.<domaine>
                   ├── /auth/v1 ──► demo-auth (GoTrue)    ──┐
                   └── /rest/v1 ──► demo-rest (PostgREST) ──┴──► Postgres, base "demo"
```

**Glossaire express :**
- **JWT** : un jeton signé que l'appli envoie à chaque requête. Il dit qui tu es et avec quel rôle. Sans le secret de l'appli, impossible d'en fabriquer un faux.
- **`anon`** : le rôle d'un visiteur. Sa clé (`ANON_KEY`) est faite pour être mise dans le code de l'appli.
- **`authenticated`** : le rôle d'un utilisateur connecté.
- **`service_role`** : le rôle administrateur, qui **ignore toutes les règles**. Sa clé reste sur un serveur, jamais dans une appli ou un site.
- **RLS** (*Row Level Security*) : des règles, dans Postgres, qui décident quelles **lignes** chacun peut lire ou écrire. La clé `anon` étant publique, c'est la RLS qui protège les données.

### 3.1 Récupérer les fichiers
Depuis le dossier `plateforme-csrv` du **Mac** :
```bash
scp -r apps nouvelle-appli.sh GUIDE.md csrv:/srv/plateforme/
```

| Fichier | Rôle |
|---|---|
| `apps/compose.yaml` | Le modèle des 2 conteneurs (Auth et API), commun à toutes les applis |
| `apps/schema.sql` | Prépare la base : rôles, cloisonnement, RLS automatique |
| `nouvelle-appli.sh` | Enchaîne tout : secrets, base, conteneurs, adresse |
| `apps/<nom>.env` | Les secrets d'une appli. Créé par le script, **jamais commité** |

### 3.2 Lire avant de lancer
Sur csrv :
```bash
cd /srv/plateforme && less apps/schema.sql
```
(`q` pour quitter.) Trois choses à repérer, ce sont celles qu'on te demandera en entretien :
1. **Le cloisonnement** (bloc 3) : `REVOKE ALL … FROM PUBLIC`. Par défaut, Postgres laisse n'importe quel compte entrer dans n'importe quelle base.
2. **La RLS automatique** (bloc 7) : chaque nouvelle table de `public` est verrouillée dès sa création. Un oubli bloque l'accès au lieu de tout exposer.
3. **Le rechargement** (bloc 8) : l'API est prévenue dès que tu changes une table.

### 3.3 Supprimer la base de test de la phase 1
Elle ne contient que l'essai de pgvector.
```bash
docker exec postgres psql -U postgres -c "DROP DATABASE test_plateforme;"
```

### 3.4 Créer l'appli `demo`
```bash
./nouvelle-appli.sh demo
```
✅ 5 étapes, puis `Prêt : https://demo-api.csrv.<domaine>`.
```bash
docker ps --format "table {{.Names}}\t{{.Status}}"
```
✅ `demo-auth` et `demo-rest` sont `Up`, à côté de `postgres`, `caddy` et `minikube`.

Le script peut être relancé sans danger : il conserve les secrets et les données. C'est aussi ainsi qu'on applique un changement dans `apps/demo.env`.

### 3.5 Créer une table et sa règle
```bash
docker exec postgres psql -U postgres -d demo -c "CREATE TABLE notes (id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY, user_id uuid NOT NULL DEFAULT auth.uid() REFERENCES auth.users, texte text NOT NULL);"
```
```bash
docker exec postgres psql -U postgres -d demo -c "CREATE POLICY proprietaire ON notes FOR ALL TO authenticated USING (user_id = auth.uid()) WITH CHECK (user_id = auth.uid());"
```
La règle dit : un utilisateur connecté ne voit et ne modifie que **ses** lignes. `auth.uid()` est l'identifiant lu dans son jeton.

### 3.6 Tester avec deux utilisateurs
Prépare des raccourcis, sans afficher les clés :
```bash
U="https://demo-api.$(grep '^DOMAINE=' .env | cut -d= -f2-)"; A=$(grep '^ANON_KEY=' apps/demo.env | cut -d= -f2-); P=$(openssl rand -hex 10)
```
```bash
inscrire() { curl -s "$U/auth/v1/signup" -H "apikey: $A" -H "Content-Type: application/json" -d "{\"email\":\"$1@example.com\",\"password\":\"$P\"}" | python3 -c "import json,sys; d=json.load(sys.stdin); print(d.get('access_token') or d)"; }
```
Inscris Alice et Bob :
```bash
ALICE=$(inscrire alice); BOB=$(inscrire bob); echo "jetons : ${#ALICE} et ${#BOB} caractères"
```
✅ Deux nombres autour de 700. Un nombre bien plus petit signale une erreur : `echo "$ALICE"` l'affiche.

Alice écrit une note :
```bash
curl -s "$U/rest/v1/notes" -H "Authorization: Bearer $ALICE" -H "Content-Type: application/json" -H "Prefer: return=representation" -d '{"texte":"secret de Alice"}'; echo
```
✅ La note est renvoyée, avec son `id`.

Qui peut la lire ?
```bash
for QUI in ALICE BOB A; do echo "$QUI : $(curl -s "$U/rest/v1/notes?select=texte" -H "Authorization: Bearer ${!QUI}")"; done
```
✅ `ALICE` voit sa note, `BOB` et `A` (le visiteur anonyme) reçoivent `[]`. **C'est le test le plus important de la phase.**

### 3.7 Vérifier le cloisonnement entre applis
Le compte de `demo` essaie d'entrer dans la base `postgres` :
```bash
docker exec -e PGPASSWORD="$(grep '^API_DB_PASSWORD=' apps/demo.env | cut -d= -f2-)" postgres psql -h postgres -U demo_api -d postgres -c "SELECT 1"
```
✅ `User does not have CONNECT privilege`. Ici, l'erreur est le bon résultat.

### 3.8 Fermer les inscriptions de `demo`
`demo` est sur Internet et accepte les inscriptions sans confirmer l'e-mail. Pratique pour tester, à ne pas laisser ouvert :
```bash
sed -i 's/^DISABLE_SIGNUP=.*/DISABLE_SIGNUP=true/' apps/demo.env && ./nouvelle-appli.sh demo
```
```bash
inscrire charlie
```
✅ `Signups not allowed for this instance`.

Une vraie appli aura besoin d'un serveur d'envoi d'e-mails (SMTP) pour confirmer les adresses et réinitialiser les mots de passe. À brancher avant d'avoir de vrais utilisateurs.

### 3.9 Sauvegarder les secrets et commiter
Copie le contenu de `apps/demo.env` dans ton gestionnaire de mots de passe : sans lui, impossible de reprendre l'appli ailleurs (phase 9).
```bash
git add apps/compose.yaml apps/schema.sql nouvelle-appli.sh caddy/ GUIDE.md && git status
```
✅ **Aucun** fichier `apps/*.env` dans la liste.
```bash
git commit -m "Phase 3 : back-end par appli (Auth, API, RLS) en une commande" && git push
```

### Utiliser l'appli dans du code
Identique à Supabase, seules l'URL et la clé changent :
```js
import { createClient } from '@supabase/supabase-js'
const supabase = createClient('https://demo-api.csrv.<domaine>', ANON_KEY)
```
Fonctionnent : `supabase.auth` et `supabase.from(...)`. Pas encore installés : Storage, Realtime et Edge Functions. Pour un jeu sans comptes, voir la phase 10.

⚠️ **Leçons apprises** (trouvées sur un banc de test local, avant csrv) :
- **CORS** : tout marchait avec `curl`, mais un navigateur aurait été refusé, car Auth n'autorisait pas l'en-tête `apikey`. `curl` ne vérifie pas le CORS, il ne peut donc pas révéler ce problème.
- **Cloisonnement** : protéger la base de l'appli ne suffisait pas, son compte pouvait encore entrer dans la base `postgres`.
- **RAM** : environ 30 Mo par appli au repos, mesurés sur le banc, contre 100 Mo estimés au départ.

---

## Phase 4 — Sauvegarde toutes les 20 minutes vers asrv

**Bilan au 22/12/2026 :**

| Vérification | Résultat obtenu |
|---|---|
| Ouvrir un terminal sur asrv avec la clé de sauvegarde | ✅ `Demande refusée` |
| Première sauvegarde manuelle | ✅ reçue sur asrv, 110 Ko |
| Restauration dans `demo_essai` | ✅ 2 utilisateurs, 1 note, « secret de Alice » |
| Lancement par systemd | ✅ `OK`, puis `Finished` |
| Première sauvegarde automatique, à 20:40 UTC | ✅ arrivée sur asrv sans intervention |
| Règle de tri installée sur asrv | ✅ toutes les heures, à la minute 17 |

**Objectif :** pouvoir perdre csrv entièrement en ne perdant que 20 minutes de données au maximum, et **avoir prouvé** que la restauration marche.

```
csrv, toutes les 20 min                               asrv
pg_dump de chaque base ─► archive.tar ──SSH──► recevoir-sauvegarde ─► /srv/sauvegardes
                          (copie locale 24 h)  (ajoute, rien d'autre)  24 h complètes + 1 par jour sur 14 jours
```

**Glossaire express :**
- **RPO** : la quantité de données qu'on accepte de perdre. Ici, 20 minutes.
- **RTO** : le temps nécessaire pour tout remettre en marche. À mesurer en phase 9.
- **`pg_dump`** : exporte une base dans un fichier cohérent, sans interrompre les applis.
- **Commande forcée** : dans `authorized_keys`, on peut imposer la seule commande qu'une clé SSH a le droit de lancer.
- **Timer systemd** : le planificateur de Linux. Contrairement à cron, il garde les logs et rattrape une exécution manquée.

**Pourquoi « ajouter, rien d'autre » :** un pirate ou un rançongiciel qui prend csrv cherche d'abord à détruire les sauvegardes. Avec cette clé, il ne peut ni les lire, ni les effacer, ni les remplacer. C'est asrv qui nomme les archives et fait le ménage.

| Fichier (dossier `sauvegarde/`) | Où il tourne | Rôle |
|---|---|---|
| `sauvegarder.sh` | csrv | Exporte, vérifie, archive, envoie |
| `plateforme-sauvegarde.service` et `.timer` | csrv | Le lancent toutes les 20 minutes |
| `recevoir-sauvegarde` | asrv | Reçoit une archive et vérifie son empreinte |
| `trier-sauvegardes` | asrv | Efface les archives trop anciennes |
| `restaurer.sh` | csrv ou Mac | Restaure dans une base **neuve**, n'écrase jamais |

### 4.1 Envoyer les fichiers
Depuis le dossier `plateforme-csrv` du **Mac** :
```bash
scp -r sauvegarde GUIDE.md csrv:/srv/plateforme/
```
```bash
scp sauvegarde/recevoir-sauvegarde sauvegarde/trier-sauvegardes asrv:/tmp/
```

### 4.2 Sur csrv : créer la clé de sauvegarde
Une clé dédiée, qui ne sert à rien d'autre :
```bash
ssh-keygen -t ed25519 -f ~/.ssh/sauvegarde_asrv -N "" -C csrv-sauvegarde && cat ~/.ssh/sauvegarde_asrv.pub
```
Garde la ligne `ssh-ed25519 …` affichée pour l'étape suivante.
```bash
printf 'Host sauvegarde-asrv\n  HostName <IP_ASRV>\n  User sauvegarde\n  IdentityFile ~/.ssh/sauvegarde_asrv\n  IdentitiesOnly yes\n' >> ~/.ssh/config
```

### 4.3 Sur asrv : préparer la réception
Depuis le Mac, `ssh asrv`. Installe les deux scripts, propriété de root :
```bash
sudo install -m 755 -o root -g root /tmp/recevoir-sauvegarde /tmp/trier-sauvegardes /usr/local/bin/
```
Crée le compte dédié, sans mot de passe, et son dossier :
```bash
sudo useradd --system --create-home --home-dir /var/lib/sauvegarde --shell /bin/bash sauvegarde
```
```bash
sudo install -d -m 700 -o sauvegarde -g sauvegarde /srv/sauvegardes /var/lib/sauvegarde/.ssh
```
Autorise la clé de csrv, **limitée à une seule commande**. Remplace `COLLE_LA_CLE_ICI` par la ligne de l'étape 4.2, en gardant les apostrophes :
```bash
echo 'restrict,command="/usr/local/bin/recevoir-sauvegarde" COLLE_LA_CLE_ICI' | sudo -u sauvegarde tee /var/lib/sauvegarde/.ssh/authorized_keys
```
```bash
sudo chmod 600 /var/lib/sauvegarde/.ssh/authorized_keys
```
Programme le ménage, une fois par heure :
```bash
echo '17 * * * * sauvegarde /usr/local/bin/trier-sauvegardes' | sudo tee /etc/cron.d/trier-sauvegardes
```

### 4.4 Sur csrv : prouver que la clé est bridée
```bash
ssh sauvegarde-asrv
```
La première fois, SSH demande si tu fais confiance au serveur : réponds `yes`.
✅ `Demande refusée`, et tu restes sur csrv. Si tu obtiens une invite sur asrv, la clé n'est pas bridée : arrête-toi là.

### 4.5 Première sauvegarde, à la main
```bash
cd /srv/plateforme && ./sauvegarde/sauvegarder.sh
```
✅ `Reçu : <date>.tar`, puis `OK <date> : 1 base(s), … octets`. Les dates sont en UTC.

Sur **asrv** :
```bash
sudo ls -lh /srv/sauvegardes
```
✅ L'archive y est.

### 4.6 Tester la restauration
Une sauvegarde jamais restaurée n'est qu'un espoir. Sur csrv, on restaure la dernière archive dans une base d'essai, à côté de la vraie :
```bash
./sauvegarde/restaurer.sh "$(ls backups/*.tar | tail -1)" demo
```
✅ `Base demo_essai restaurée`, avec 2 utilisateurs (Alice et Bob) et 1 note.
```bash
docker exec postgres psql -U postgres -d demo_essai -c "SELECT texte FROM notes;"
```
✅ `secret de Alice`.

Supprime ensuite la base d'essai (vérifie bien le `_essai`) :
```bash
docker exec postgres psql -U postgres -c "DROP DATABASE demo_essai;"
```

### 4.7 Automatiser
```bash
sudo install -m 644 sauvegarde/plateforme-sauvegarde.service sauvegarde/plateforme-sauvegarde.timer /etc/systemd/system/
```
```bash
sudo systemctl daemon-reload && sudo systemctl enable --now plateforme-sauvegarde.timer
```
Lance une fois le service lui-même, pour vérifier qu'il marche aussi sans toi :
```bash
sudo systemctl start plateforme-sauvegarde.service; journalctl -u plateforme-sauvegarde.service -n 8 --no-pager
```
✅ Une ligne `OK …`, puis `Finished`.
```bash
systemctl list-timers plateforme-sauvegarde.timer --no-pager
```
✅ `NEXT` tombe à `:00`, `:20` ou `:40`. Attends ce moment, puis vérifie sur asrv qu'une nouvelle archive est arrivée **toute seule**.

### 4.8 Commiter
```bash
git add sauvegarde/ GUIDE.md && git status
```
✅ Ni `backups/`, ni `.env`.
```bash
git commit -m "Phase 4 : sauvegarde toutes les 20 min vers un serveur distant en ajout seul" && git push
```

### Ce que cette phase ne couvre pas encore
- **Les secrets** (`.env` et `apps/*.env`) ne sont pas dans les archives : ils sont dans le gestionnaire de mots de passe.
- **Les archives ne sont pas chiffrées sur asrv** : quelqu'un qui y serait administrateur pourrait lire les données. Le chiffrement arrive en phase 5.
- **Personne n'est prévenu si une sauvegarde échoue** : c'est la phase 6. D'ici là, jette un œil à `systemctl list-timers`.

### Reconstruction complète, testée sur un banc local
Sur un Postgres vierge, avec les `.env` remis en place :
1. Les comptes : `tar xOf archive.tar comptes.sql | docker exec -i postgres psql -U postgres -q`. L'erreur `role "postgres" already exists` est normale.
2. Chaque base : `./sauvegarde/restaurer.sh archive.tar demo demo`
3. Chaque appli : `./nouvelle-appli.sh demo`

Résultat sur le banc : Alice se reconnecte avec son ancien mot de passe et retrouve sa note, Bob ne la voit toujours pas. 7 secondes pour deux petites bases. Cela servira de base à la phase 9.

---

## Phase 6 — Alertes Telegram et durcissement ✅ terminée le 22/12/2026

**Objectif :** être prévenu sur ton téléphone quand quelque chose casse, au lieu de le découvrir trop tard.

**Bilan au 22/12/2026 :** messages d'essai reçus des deux serveurs, tous les contrôles à `ok`, et une vraie panne (`docker stop demo-rest`) signalée par 🔴 puis ✅ sur le téléphone. SSH : `PermitRootLogin no`, mots de passe refusés, reconnexion vérifiée sur les deux serveurs.

**Principe : les deux serveurs se surveillent l'un l'autre.** Un serveur éteint ne peut pas prévenir qu'il est éteint.

| Qui surveille | Quoi |
|---|---|
| **asrv** | L'arrivée des archives (alerte au-delà de 60 min), la réponse HTTPS de `demo` vue d'Internet, son disque |
| **csrv** | L'envoi des sauvegardes (donc une panne d'asrv), les conteneurs arrêtés ou en mauvaise santé, son disque |

Contrôle toutes les 5 minutes. L'alerte part au **2e échec de suite**, est rappelée toutes les 6 h, et un message ✅ annonce le retour à la normale.

### 6.1 Créer le bot Telegram
Dans Telegram :
1. Cherche **@BotFather** (avec le badge bleu), envoie `/newbot`, puis choisis un nom et un identifiant finissant par `bot`.
2. Il te donne un **jeton** du type `123456:ABC…`. C'est un secret : range-le dans ton gestionnaire de mots de passe, ne le colle nulle part ailleurs.
3. Ouvre la conversation avec **ton** bot et envoie-lui `bonjour`. Sans ce message, il n'a pas le droit de t'écrire.

### 6.2 Envoyer les fichiers
Depuis le dossier `plateforme-csrv` du **Mac** :
```bash
scp -r surveillance GUIDE.md csrv:/srv/plateforme/
```
```bash
scp -r surveillance asrv:/tmp/
```

### 6.3 Installer sur asrv
Sur **asrv** :
```bash
cd /tmp/surveillance && sudo install -m 755 surveiller /usr/local/bin/
```
Saisis le jeton (rien ne s'affiche, c'est voulu) :
```bash
read -rsp "Jeton : " T; echo
```
Récupère l'identifiant de ta conversation :
```bash
C=$(printf 'url = "https://api.telegram.org/bot%s/getUpdates"\n' "$T" | curl -s -K - | python3 -c "import json,sys; print(json.load(sys.stdin)['result'][-1]['message']['chat']['id'])"); echo "Conversation : $C"
```
✅ Un nombre. En cas d'erreur `list index out of range`, renvoie `bonjour` au bot et recommence.

Écris la configuration, lisible par root seul :
```bash
sudo install -m 600 /dev/null /etc/plateforme-alertes.env
```
```bash
sed -e "s/^TELEGRAM_TOKEN=.*/TELEGRAM_TOKEN=$T/" -e "s/^TELEGRAM_CHAT=.*/TELEGRAM_CHAT=$C/" -e "s#^URLS=.*#URLS=https://demo-api.csrv.<domaine>/auth/v1/health#" alertes-asrv.env.example | sudo tee /etc/plateforme-alertes.env > /dev/null
```
Installe le service, sous le compte `sauvegarde`, le seul à pouvoir lire le dossier des archives :
```bash
sed 's/^Type=oneshot/Type=oneshot\nUser=sauvegarde/' plateforme-alertes.service | sudo tee /etc/systemd/system/plateforme-alertes.service > /dev/null
```
```bash
sudo install -m 644 plateforme-alertes.timer /etc/systemd/system/ && sudo systemctl daemon-reload && sudo systemctl enable --now plateforme-alertes.timer
```
Envoie le message d'essai :
```bash
sudo bash -c 'set -a; . /etc/plateforme-alertes.env; surveiller essai'
```
✅ `👋 asrv : les alertes fonctionnent.` sur ton téléphone.
```bash
sudo systemctl start plateforme-alertes.service; sudo journalctl -u plateforme-alertes.service -n 6 --no-pager
```
✅ `ok` pour le disque, la sauvegarde et `demo-api…`.

### 6.4 Installer sur csrv
Sur **csrv**, même principe avec l'autre configuration :
```bash
cd /srv/plateforme/surveillance && sudo install -m 755 surveiller /usr/local/bin/
```
```bash
read -rsp "Jeton : " T; echo
```
Remets le numéro de conversation trouvé à l'étape 6.3 :
```bash
C=NUMERO_DE_CONVERSATION
```
```bash
sudo install -m 600 /dev/null /etc/plateforme-alertes.env
```
```bash
sed -e "s/^TELEGRAM_TOKEN=.*/TELEGRAM_TOKEN=$T/" -e "s/^TELEGRAM_CHAT=.*/TELEGRAM_CHAT=$C/" alertes-csrv.env.example | sudo tee /etc/plateforme-alertes.env > /dev/null
```
```bash
sed 's/^Type=oneshot/Type=oneshot\nUser=opc/' plateforme-alertes.service | sudo tee /etc/systemd/system/plateforme-alertes.service > /dev/null
```
```bash
sudo install -m 644 plateforme-alertes.timer /etc/systemd/system/ && sudo systemctl daemon-reload && sudo systemctl enable --now plateforme-alertes.timer
```
```bash
sudo systemctl start plateforme-alertes.service; journalctl -u plateforme-alertes.service -n 6 --no-pager
```
✅ `ok` pour le disque, l'envoi de la sauvegarde et les conteneurs.

**Si l'envoi échoue :**

| Erreur | Cause |
|---|---|
| `404` | Jeton mal collé : recommence depuis la saisie du jeton |
| `400` | Jeton bon, mais numéro de conversation vide ou faux |
| `list index out of range` (étape 6.3) | Jeton bon, mais tu n'as pas encore écrit au bot |

### 6.5 Provoquer une vraie panne
Une alarme qu'on n'a jamais entendue sonner ne prouve rien. Sur csrv, arrête l'API de `demo` et lance deux contrôles :
```bash
docker stop demo-rest && sudo systemctl start plateforme-alertes.service && sudo systemctl start plateforme-alertes.service
```
✅ `🔴 csrv : conteneurs. demo-rest (Exited…)` sur ton téléphone.
```bash
docker start demo-rest && sudo systemctl start plateforme-alertes.service
```
✅ `✅ csrv : rétabli, conteneurs`.

### 6.6 Mises à jour de sécurité automatiques sur csrv
asrv les a déjà. Sur csrv :
```bash
sudo dnf install -y dnf-automatic
```
```bash
sudo sed -i -e 's/^upgrade_type.*/upgrade_type = security/' -e 's/^apply_updates.*/apply_updates = yes/' /etc/dnf/automatic.conf && grep -E '^(upgrade_type|apply_updates)' /etc/dnf/automatic.conf
```
✅ `security` et `yes`.
```bash
sudo systemctl enable --now dnf-automatic.timer
```

### 6.7 Resserrer SSH, sur les deux serveurs
Les mots de passe sont déjà refusés partout. On ferme aussi la connexion directe en root et une fonction inutile.

⚠️ **Garde ta session ouverte** pendant cette étape : si quelque chose se passe mal, elle te permet de revenir en arrière.
```bash
printf 'PermitRootLogin no\nX11Forwarding no\n' | sudo tee /etc/ssh/sshd_config.d/00-durcissement.conf && sudo sshd -t && echo "configuration valide"
```
Seulement si tu vois `configuration valide` :
```bash
sudo systemctl reload sshd 2>/dev/null || sudo systemctl reload ssh
```
```bash
sudo sshd -T | grep -E '^(permitrootlogin|x11forwarding|passwordauthentication)'
```
✅ Trois fois `no`. Ouvre ensuite un **nouveau** terminal et reconnecte-toi, avant de fermer l'ancien.

**Et fail2ban ?** Il bannit les adresses qui essaient des mots de passe. Les deux serveurs reçoivent plus de 1 000 tentatives par jour, mais aucune ne peut réussir, puisque seules les clés sont acceptées. Il n'apporterait surtout que des logs plus propres, au prix d'un dépôt de paquets en plus et d'un risque de se bannir soi-même. Choix : ne pas l'installer.

### 6.8 Commiter
Sur csrv :
```bash
cd /srv/plateforme && git add surveillance/ GUIDE.md && git status
```
✅ Seulement des `.env.example`, aucun `.env`.
```bash
git commit -m "Phase 6 : surveillance croisée, alertes Telegram et durcissement" && git push
```

**À chaque nouvelle appli :** ajoute son adresse à `URLS` dans `/etc/plateforme-alertes.env` sur asrv, séparée par une espace, avec des guillemets autour de l'ensemble.

---

## Phase 7 — Voir et modifier les bases avec une interface ✅ terminée le 22/12/2026

**Bilan :** connexion de DBeaver réussie par le tunnel, port 5432 vérifié fermé depuis Internet.

**Objectif :** parcourir les tables et modifier des lignes comme dans Supabase Studio, sans rien exposer sur Internet.

**Choix :** une application sur le Mac (**DBeaver**, gratuite), reliée par un **tunnel SSH**. Rien de plus à installer, à mettre à jour ou à protéger sur le serveur, et une seule connexion montre toutes les bases. Supabase Studio et pgAdmin auraient consommé de la RAM en permanence et ajouté une page de connexion à défendre.

```
DBeaver (Mac) ─► localhost:15432 ══ tunnel SSH chiffré ══► csrv 127.0.0.1:5432 ─► Postgres
```

**Glossaire express :**
- **Tunnel SSH** : un port du Mac relié à un port du serveur à travers la connexion SSH. Sans ta clé SSH, pas d'accès.
- **`127.0.0.1`** : la machine elle-même. Un port ouvert sur cette adresse est invisible du reste du réseau.

### 7.1 Ouvrir Postgres à csrv seulement
Sur **csrv** :
```bash
cd /srv/plateforme && sed -i -e '/container_name: postgres/a\    ports:\n      - "127.0.0.1:5432:5432"' -e 's/# Pas de section "ports".*/# 127.0.0.1 : joignable depuis csrv et par tunnel SSH, jamais depuis Internet./' compose.yaml && git diff compose.yaml
```
✅ Deux lignes ajoutées (`ports:` et `127.0.0.1:5432:5432`) et un commentaire modifié. Ne lance la commande qu'une fois.

⚠️ Le `127.0.0.1` est essentiel. Avec `5432:5432` seul, Docker ouvrirait le port sur toutes les adresses en passant **devant** firewalld.

Applique (les applis sont coupées quelques secondes) :
```bash
docker compose up -d postgres && sleep 12 && docker compose ps postgres
```
✅ `healthy`, avec `127.0.0.1:5432->5432/tcp`.

### 7.2 Vérifier depuis l'extérieur
Depuis le **Mac**, sans tunnel :
```bash
nc -z -w 5 <IP_PUBLIQUE> 5432 && echo "DANGER : ouvert" || echo "OK : fermé depuis Internet"
```
✅ `OK : fermé depuis Internet`.

### 7.3 Installer DBeaver, sur le Mac
```bash
brew install --cask dbeaver-community
```

### 7.4 Ouvrir le tunnel
Dans un terminal du Mac, à laisser ouvert tant que tu utilises DBeaver :
```bash
ssh -N -L 15432:127.0.0.1:5432 csrv
```
✅ Rien ne s'affiche et la commande ne rend pas la main : le tunnel est ouvert. `Ctrl+C` le ferme.

### 7.5 Se connecter
Dans DBeaver : **Nouvelle connexion** → **PostgreSQL**, puis :

| Champ | Valeur |
|---|---|
| Hôte | `localhost` |
| Port | `15432` |
| Base de données | `postgres` |
| Afficher toutes les bases de données | **coché** |
| Utilisateur | `postgres` |
| Mot de passe | `POSTGRES_PASSWORD`, dans ton gestionnaire de mots de passe |

Clique sur **Tester la connexion** (DBeaver propose de télécharger le pilote PostgreSQL : accepte), puis **Terminer**.

Ouvre ensuite `demo` → `Schemas` → `public` → `Tables` → `notes` (double-clic) → onglet **Data** (*Données* en français).
✅ « secret de Alice ».

⚠️ **Tu es connecté en super-administrateur.** La RLS ne s'applique pas à toi : tu vois et peux effacer les données de tout le monde. Avant une suppression ou une modification en masse, lance une sauvegarde sur csrv : `./sauvegarde/sauvegarder.sh`.

Une table créée ici dans `public` reçoit automatiquement la RLS, comme en ligne de commande. Il te reste à écrire ses règles (`CREATE POLICY`), sinon l'appli n'y verra rien.

### 7.6 Commiter
Sur csrv :
```bash
git add compose.yaml GUIDE.md && git status
```
```bash
git commit -m "Phase 7 : administration par tunnel SSH" && git push
```

---

## Phase 9 — Reprise sur le Mac si csrv tombe

**Objectif :** remettre les applis en ligne depuis le Mac, aux **mêmes adresses**, puis revenir sur csrv sans perdre ce qui a été écrit entre-temps.

```
visiteur ─► asrv :443 (relais) ══ tunnel SSH ══► Mac : Caddy ─► applis ─► Postgres
```

asrv transmet les octets sans les déchiffrer : le certificat HTTPS et les secrets restent sur le Mac.

**Pourquoi pas Cloudflare Tunnel, prévu au départ ?** La solution durable oblige à confier tout le DNS du domaine à Cloudflare, mails compris. Avec asrv comme relais, une seule ligne DNS change. Limite : si csrv **et** asrv tombent ensemble, cette reprise ne marche pas.

| Script (dossier `reprise/`) | Où | Rôle |
|---|---|---|
| `demarrer.sh` | Mac | Reconstruit la plateforme depuis une archive |
| `tunnel.sh` | Mac | Relie le Mac au relais, se reconnecte seul, empêche la veille |
| `relais.sh` | asrv | Ouvre ou ferme les ports 80 et 443 |
| `revenir.sh` | csrv | Reprend les données du Mac, garde les anciennes bases renommées |
| `nettoyer-mac.sh` | Mac | Efface la copie du Mac. Refuse de tourner sur un serveur |

**La règle à ne jamais enfreindre : un seul serveur actif à la fois.** Si csrv et le Mac acceptent des écritures en même temps, on obtient deux versions des données, impossibles à fusionner.

### 9.1 Publier les scripts
Depuis le dossier `plateforme-csrv` du **Mac** :
```bash
scp -r reprise sauvegarde nouvelle-appli.sh GUIDE.md csrv:/srv/plateforme/
```
```bash
scp reprise/relais.sh asrv:
```
Sur **csrv** :
```bash
cd /srv/plateforme && git add reprise/ sauvegarde/ nouvelle-appli.sh GUIDE.md && git status
```
```bash
git commit -m "Phase 9 : reprise sur le Mac via un relais, et retour" && git push
```

### 9.2 Répétition, sans toucher à la production
Sur le **Mac**, Docker Desktop ouvert. On part de GitHub, comme en vrai :
```bash
git clone https://github.com/xd4fyi/plateforme-csrv.git ~/plateforme-reprise && cd ~/plateforme-reprise
```
Recrée les deux fichiers de secrets **depuis ton gestionnaire de mots de passe**. Ne les copie pas depuis csrv : le jour de la panne, tu ne pourras pas.
```bash
nano .env
```
```bash
nano apps/demo.env
```
Pour la répétition, remplace le domaine par une adresse qui ne sort pas du Mac :
```bash
sed -i '' 's/^DOMAINE=.*/DOMAINE=csrv.localhost/' .env apps/*.env && chmod 600 .env apps/*.env
```
Récupère la dernière archive sur asrv :
```bash
N=$(ssh asrv 'sudo ls /srv/sauvegardes | tail -1') && ssh asrv "sudo cat /srv/sauvegardes/$N" > "$N" && ls -lh "$N"
```
Démarre :
```bash
./reprise/demarrer.sh "$N"
```
✅ `Plateforme prête sur le Mac en … s`.
```bash
curl -sk https://demo-api.csrv.localhost/auth/v1/health; docker exec postgres psql -U postgres -d demo -c "SELECT texte FROM notes;"
```
✅ `GoTrue…`, puis « secret de Alice ». Tu viens de reconstruire la plateforme sans csrv.

Efface cette copie avant la suite :
```bash
./reprise/nettoyer-mac.sh
```

### 9.3 Vraie bascule, chronométrée
À faire quand `demo` est la seule appli. Note l'heure de départ.

**a) Sur csrv : simuler la panne.** (Dans une vraie panne, saute cette étape.)
```bash
cd /srv/plateforme && sudo systemctl stop plateforme-sauvegarde.timer && ./sauvegarde/sauvegarder.sh && docker stop caddy
```
Ton téléphone va recevoir des alertes 🔴 dans les 10 minutes : c'est le comportement attendu.

**b) Sur asrv : ouvrir le relais.**
```bash
sudo bash relais.sh ouvrir
```

**c) Chez OVH : basculer le DNS.** Zone DNS → entrée `*.csrv` → cible `<IP_ASRV>`, TTL 300.

**d) Sur le Mac, terminal 1 : le tunnel.** À laisser ouvert, Mac branché et capot ouvert :
```bash
cd ~/plateforme-reprise && ./reprise/tunnel.sh
```

**e) Sur le Mac, terminal 2 : la plateforme.**
```bash
cd ~/plateforme-reprise && sed -i '' 's/^DOMAINE=.*/DOMAINE=csrv.<domaine>/' .env apps/*.env
```
```bash
N=$(ssh asrv 'sudo ls /srv/sauvegardes | tail -1') && ssh asrv "sudo cat /srv/sauvegardes/$N" > "$N" && ./reprise/demarrer.sh "$N"
```
Le script attend le DNS avant de lancer Caddy : trop tôt, Let's Encrypt échouerait et bloquerait les certificats pendant une heure.

**f) Vérifier depuis ton téléphone, en 4G ou 5G**, donc hors de ton réseau :
`https://demo-api.csrv.<domaine>/auth/v1/health`
✅ `GoTrue…`, sans alerte de sécurité. **Note l'heure : c'est ton temps de reprise (RTO).**

**g) Écrire une donnée pendant la « panne »** :
```bash
docker exec postgres psql -U postgres -d demo -c "INSERT INTO notes (user_id, texte) SELECT id, 'écrite pendant la panne' FROM auth.users WHERE email = 'alice@example.com';"
```

Si la panne dure, sauvegarde aussi le Mac de temps en temps : `SAUVEGARDE_SSH=aucun ./sauvegarde/sauvegarder.sh`

### 9.4 Retour sur csrv
**a) Mac, terminal 1 :** `Ctrl+C` pour fermer le tunnel. Plus personne n'écrit nulle part : c'est ce qui rend le retour sûr.

**b) Mac, terminal 2 :** exporter et envoyer.
```bash
SAUVEGARDE_SSH=aucun ./sauvegarde/sauvegarder.sh && scp "$(ls backups/*.tar | tail -1)" csrv:/tmp/retour.tar
```

**c) Sur csrv :** reprendre les données. Les anciennes bases sont renommées, pas effacées.
```bash
cd /srv/plateforme && docker start caddy && sleep 3 && ./reprise/revenir.sh /tmp/retour.tar
```
✅ `public.notes : 2`, puis `Retour terminé`.
```bash
docker exec postgres psql -U postgres -d demo -c "SELECT texte FROM notes;"
```
✅ « secret de Alice » **et** « écrite pendant la panne ».

**d) Chez OVH :** remets la cible de `*.csrv` sur `<IP_PUBLIQUE>`.

**e) Sur csrv :** relancer les sauvegardes.
```bash
sudo systemctl start plateforme-sauvegarde.timer && ./sauvegarde/sauvegarder.sh && rm /tmp/retour.tar
```

**f) Quand le DNS est revenu** (`dig +short demo-api.csrv.<domaine> @1.1.1.1` affiche `<IP_PUBLIQUE>`), sur **asrv** :
```bash
sudo bash relais.sh fermer
```

**g) Sur le Mac :** effacer la copie, qui contient des données et des secrets.
```bash
cd ~/plateforme-reprise && ./reprise/nettoyer-mac.sh
```
Supprime ensuite le dossier `~/plateforme-reprise` dans le Finder.

⚠️ **Dans une vraie panne**, csrv peut redémarrer tout seul et recommencer à envoyer des archives **périmées** à asrv. Pour le retour, utilise donc toujours l'archive faite **sur le Mac**, jamais la dernière d'asrv.

⚠️ **Leçon apprise sur le banc :** au premier essai du retour, l'API répondait `503` alors que le script annonçait « Prêt ». Elle avait redémarré avant que ses droits soient remis, et le script ne vérifiait que l'Auth. Il vérifie maintenant les deux.

---

## Phase 10 — Première vraie appli : le jeu Faux Frère ✅ terminée le 24/12/2026

**Bilan :**

| Vérification sur csrv | Résultat obtenu |
|---|---|
| 8 parties complètes jouées par un robot depuis le Mac, de 3 à 16 téléphones | ✅ 7 380 vérifications, 0 ratée |
| Lire les tables du jeu avec la clé publique | ✅ refusé (codes 404 et 406) |
| S'inscrire | ✅ `signup_disabled` (code 422) |
| Le compte du jeu tente d'entrer dans la base `demo` | ✅ `User does not have CONNECT privilege` |
| Temps de réponse depuis le Mac | ✅ environ 50 ms |
| Mémoire des deux conteneurs | ✅ 36 Mo |
| Sauvegarde automatique de 21:40 UTC | ✅ 2 bases, reçue sur asrv |
| Restauration dans `fauxfrere_essai` | ✅ mêmes fonctions que la vraie base, puis base d'essai supprimée |
| Surveillance depuis asrv | ✅ `ok` pour `demo-api…` et `fauxfrere-api…` |

**Objectif :** permettre à des amis de jouer ensemble, chacun sur son téléphone, sans créer de compte et sans qu'un téléphone puisse tricher.

```
téléphones ──► https://fauxfrere-api.csrv.<domaine>/rest/v1/rpc/…
                 └── 4 fonctions : creer, rejoindre, etat, agir ──► schéma privé "jeu" (salles, joueurs)
```

**Glossaire express :**
- **RPC** (*Remote Procedure Call*) : l'appli appelle une fonction de la base au lieu de lire une table. PostgREST expose chaque fonction du schéma `public` à l'adresse `/rest/v1/rpc/<nom>`.
- **`SECURITY DEFINER`** : la fonction s'exécute avec les droits de son propriétaire, pas de celui qui l'appelle. Elle peut donc lire des tables que le téléphone, lui, ne voit pas.
- **`search_path` figé** : une fonction `SECURITY DEFINER` doit fixer où elle cherche ses tables. Sinon, quelqu'un pourrait lui faire utiliser une fausse table du même nom.
- **Interrogation régulière** (*polling*) : sans Realtime, chaque téléphone demande toutes les 1 à 2 secondes si quelque chose a changé.

**Pourquoi des fonctions plutôt que des tables avec RLS, comme en phase 3 ?** La RLS filtre des **lignes**. Ici, il faut cacher des **colonnes** selon le moment : le rôle d'un joueur est secret, puis visible quand il est éliminé. Une seule fonction, `jeu.vue`, décide de tout ce qu'un téléphone reçoit. C'est plus simple à relire et à tester.

**Pourquoi pas de comptes ?** Une soirée ne mérite pas une inscription. Chaque téléphone tire au hasard un secret de 128 bits, et la base n'en garde que l'empreinte SHA-256.

### 10.1 Créer l'appli
Sur csrv :
```bash
cd /srv/plateforme && ./nouvelle-appli.sh fauxfrere
```
✅ `Prêt : https://fauxfrere-api.csrv.<domaine>`.

Le jeu n'utilise pas Auth, on ferme donc les inscriptions tout de suite :
```bash
sed -i 's/^DISABLE_SIGNUP=.*/DISABLE_SIGNUP=true/' apps/fauxfrere.env && ./nouvelle-appli.sh fauxfrere
```

### 10.2 Alléger le journal
Une partie à 10 téléphones, c'est jusqu'à 10 requêtes par seconde, donc autant de lignes de journal. On n'enregistre pas celles de `etat`, les autres restent :
```bash
sed -i '/import journal/a\	@etat path /rest/v1/rpc/etat\n	log_skip @etat' caddy/sites/fauxfrere.caddy
```
Ne lance la commande qu'une fois, puis vérifie et recharge :
```bash
docker exec caddy caddy validate --config /etc/caddy/Caddyfile && docker exec caddy caddy reload --config /etc/caddy/Caddyfile
```
⚠️ `nouvelle-appli.sh` réécrit ce fichier : refais cette étape si tu le relances.

### 10.3 Installer les règles du jeu
Le fichier SQL est dans le dossier du jeu, pas dans ce dépôt. Depuis ce dossier, sur le **Mac** :
```bash
ssh csrv 'docker exec -i postgres psql -U postgres -v ON_ERROR_STOP=1 -q -d fauxfrere' < serveur/faux-frere.sql
```
✅ Aucune ligne `ERROR`. Le fichier peut être relancé sans danger : tout est dans une transaction, donc une erreur annule l'ensemble.

**Raccourci :** `./serveur/installer.sh`, dans le dossier du jeu, enchaîne 10.1 à 10.4. C'est lui qui a servi le 24/12.

### 10.4 Tester avec de vraies parties
Toujours depuis le dossier du jeu, sur le **Mac** :
```bash
CLE=$(ssh csrv "grep '^ANON_KEY=' /srv/plateforme/apps/fauxfrere.env | cut -d= -f2-") node serveur/tester.mjs https://fauxfrere-api.csrv.<domaine>/rest/v1
```
✅ `0 ratées`. À chaque étape, le robot fouille tout ce que reçoit chaque téléphone, à la recherche du mot ou du rôle d'un autre. Il efface ses parties à la fin.

### 10.5 Vérifier les portes
```bash
curl -s -o /dev/null -w '%{http_code}\n' https://fauxfrere-api.csrv.<domaine>/rest/v1/salles
```
✅ `404` : la table n'existe pas pour l'API, puisque le schéma `jeu` n'est pas exposé.

Sur csrv, le cloisonnement avec les autres applis :
```bash
docker exec -e PGPASSWORD="$(grep '^API_DB_PASSWORD=' apps/fauxfrere.env | cut -d= -f2-)" postgres psql -h postgres -U fauxfrere_api -d demo -c "SELECT 1"
```
✅ `User does not have CONNECT privilege`.

### 10.6 Surveiller l'adresse
Comme pour chaque nouvelle appli (voir 6.8). Sur **asrv** :
```bash
sudo sed -i 's#^URLS=.*#URLS="https://demo-api.csrv.<domaine>/auth/v1/health https://fauxfrere-api.csrv.<domaine>/auth/v1/health"#' /etc/plateforme-alertes.env
```
```bash
sudo systemctl start plateforme-alertes.service; sudo journalctl -u plateforme-alertes.service -n 6 --no-pager
```
✅ `ok` pour `demo-api…` et `fauxfrere-api…`.

### 10.7 Vérifier la sauvegarde
Rien à configurer : `sauvegarder.sh` prend toutes les bases. Après la prochaine exécution, sur csrv :
```bash
tar tf "$(ls backups/*.tar | tail -1)"
```
✅ `fauxfrere.dump` est dans la liste. Essaie ensuite une restauration, comme en 4.6 :
```bash
./sauvegarde/restaurer.sh "$(ls backups/*.tar | tail -1)" fauxfrere
```
```bash
docker exec postgres psql -U postgres -c "DROP DATABASE fauxfrere_essai;"
```

### 10.8 Sauvegarder les secrets
Le fichier est sur csrv, dans `/srv/plateforme/apps/`. Copie son contenu dans ton gestionnaire de mots de passe, comme en 3.9. Sans lui, la clé publique déjà livrée dans l'app ne marcherait plus après une reprise (phase 9).

### 10.9 Commiter
Sur csrv :
```bash
cd /srv/plateforme && git add caddy/sites/fauxfrere.caddy GUIDE.md && git status
```
✅ Deux fichiers, aucun `.env`.
```bash
git commit -m "Phase 10 : première vraie appli, un jeu sans comptes (RPC, schéma privé)" && git push
```

### Données personnelles
Le jeu enregistre seulement les prénoms ou surnoms tapés par les joueurs. Une salle inactive depuis plus de 12 heures est effacée à la création de la suivante. Une copie peut rester dans les sauvegardes, 24 heures sur csrv et jusqu'à 14 jours sur asrv : à indiquer dans la fiche de confidentialité des stores.

### Refaire la même chose pour un autre jeu
1. `./nouvelle-appli.sh <nom>`, puis fermer les inscriptions si le jeu n'a pas de comptes.
2. Tables dans un schéma privé, jamais dans `public`.
3. Quelques fonctions `SECURITY DEFINER` avec `search_path` figé, ouvertes à `anon` seulement (`REVOKE … FROM PUBLIC`, puis `GRANT … TO anon`).
4. Le serveur décide de tout. Le téléphone affiche.
5. Un robot qui joue **et qui triche**, avant de mettre en ligne.

**La limite :** interroger la base chaque seconde convient à un jeu qui avance par étapes. Un jeu d'action en direct aura besoin d'un vrai service temps réel.

⚠️ **Leçons apprises** (sur un banc local, avant csrv) :
- **En PL/pgSQL, `IF n < CASE … THEN … END THEN`** est une erreur de syntaxe : le premier `THEN` ferme le `IF`. Il faut mettre le `CASE` entre parenthèses.
- **Un compteur peut trahir un secret.** « 6 sur 6 ont choisi » alors que la nuit continue révélait que les deux intrus n'étaient pas d'accord. Le serveur n'annonce donc jamais que tout le monde a répondu.
- **Les doubles appuis** faisaient craindre une étape sautée. Chaque action indique l'étape où elle a été faite, et le serveur ignore celles qui arrivent en retard.

---

## Phases suivantes (le détail viendra au fur et à mesure)

**Phase 5 — Deuxième destination.** Options, de la meilleure à la moins bonne :
1. **Hetzner Storage Box** (environ 4 €/mois, en Allemagne) ou **Backblaze B2** (10 Go gratuits), via `rclone`. C'est un autre fournisseur et un autre pays : le vrai « hors site ».
2. **Oracle Object Storage** (gratuit jusqu'à 20 Go), mais c'est le même fournisseur que csrv.
3. **bsrv** : gratuit, mais probablement chez le même hébergeur qu'asrv, et injoignable le 20/12.

Avec B2 : ajouter une **règle de cycle de vie « ne garder que la dernière version »** sur le bucket. Sinon, les fichiers supprimés restent en versions cachées et continuent de compter dans les 10 Go.
Dans tous les cas, **chiffrement avant envoi** avec `age`, pour que l'hébergeur ne puisse pas lire tes données.

**Phase 8 — Migration.** Squadd et StrataQuest passent de Supabase cloud à csrv (`pg_dump`, puis restauration, puis bascule des URL et des clés). Cela libère les deux places gratuites de Supabase.
