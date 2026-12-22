#!/bin/bash
# Crée le back-end complet d'une appli : base, comptes, Auth, API, adresse HTTPS.
# Usage : ./nouvelle-appli.sh <nom>     (peut être relancé sans danger)
set -euo pipefail
cd "$(dirname "$0")"
umask 077

APP="${1:-}"
[[ "$APP" =~ ^[a-z][a-z0-9]{1,19}$ ]] || { echo "Usage : $0 <nom> (2 à 20 caractères : minuscules et chiffres)"; exit 1; }
case "$APP" in postgres|template0|template1|caddy|plateforme|minikube) echo "Nom réservé : $APP"; exit 1;; esac

DOMAINE=$(grep '^DOMAINE=' .env | cut -d= -f2-)
[ -n "$DOMAINE" ] || { echo "DOMAINE manque dans .env"; exit 1; }
ENVF="apps/$APP.env"

# Fabrique une clé d'API : un jeton JWT signé avec le secret de l'appli, valable 10 ans.
b64() { openssl base64 -A | tr '+/' '-_' | tr -d '='; }
cle() {
  local now corps; now=$(date +%s)
  corps="$(printf '{"alg":"HS256","typ":"JWT"}' | b64).$(printf '{"role":"%s","iss":"supabase","iat":%d,"exp":%d}' "$1" "$now" $((now + 315360000)) | b64)"
  printf '%s.%s' "$corps" "$(printf '%s' "$corps" | openssl dgst -sha256 -hmac "$JWT_SECRET" -binary | b64)"
}

echo "1/5 Secrets : $ENVF"
if [ ! -f "$ENVF" ]; then
  JWT_SECRET=$(openssl rand -hex 32)
  cat > "$ENVF.tmp" <<FIN
APP=$APP
DOMAINE=$DOMAINE
SITE_URL=http://localhost:3000
DISABLE_SIGNUP=false
MAILER_AUTOCONFIRM=true
AUTH_DB_PASSWORD=$(openssl rand -hex 24)
API_DB_PASSWORD=$(openssl rand -hex 24)
JWT_SECRET=$JWT_SECRET
ANON_KEY=$(cle anon)
SERVICE_ROLE_KEY=$(cle service_role)
FIN
  mv "$ENVF.tmp" "$ENVF"
else
  echo "    déjà présents, conservés"
fi
lire() { grep "^$1=" "$ENVF" | cut -d= -f2-; }

echo "2/5 Base de données : $APP"
PSQL="docker exec -i postgres psql -U postgres -v ON_ERROR_STOP=1 -q"
[ "$($PSQL -tAc "SELECT 1 FROM pg_database WHERE datname='$APP'" </dev/null)" = 1 ] || $PSQL -c "CREATE DATABASE $APP" </dev/null
{ printf "\\\\set app '%s'\n\\\\set auth_pw '%s'\n\\\\set api_pw '%s'\n" "$APP" "$(lire AUTH_DB_PASSWORD)" "$(lire API_DB_PASSWORD)"
  cat apps/schema.sql; } | $PSQL -d "$APP" 2>&1 | { grep -v NOTICE || true; }

echo "3/5 Conteneurs : $APP-auth et $APP-rest"
docker compose -p "$APP" --env-file "$ENVF" -f apps/compose.yaml up -d --quiet-pull

echo "4/5 Adresse : https://$APP-api.$DOMAINE"
cat > "caddy/sites/$APP.caddy" <<FIN
$APP-api.{\$DOMAINE} {
	import securite
	import journal
	handle_path /auth/v1/* {
		reverse_proxy $APP-auth:9999
	}
	handle_path /rest/v1/* {
		reverse_proxy $APP-rest:3000
	}
	handle {
		respond "Not found" 404
	}
}
FIN
chmod 644 "caddy/sites/$APP.caddy"
docker exec caddy caddy validate --config /etc/caddy/Caddyfile >/dev/null 2>&1 || { echo "Configuration Caddy invalide"; exit 1; }
docker exec caddy caddy reload --config /etc/caddy/Caddyfile >/dev/null 2>&1

echo "5/5 Démarrage d'Auth et de l'API"
for i in $(seq 1 30); do
  if docker exec caddy wget -qO- "http://$APP-auth:9999/health" >/dev/null 2>&1 &&
     docker exec caddy wget -qO- "http://$APP-rest:3000/" >/dev/null 2>&1; then
    echo "Prêt : https://$APP-api.$DOMAINE (clés dans $ENVF)"; exit 0
  fi
  sleep 2
done
echo "Auth ou API ne répond pas. Voir : docker logs $APP-auth --tail 30 ; docker logs $APP-rest --tail 30"; exit 1
