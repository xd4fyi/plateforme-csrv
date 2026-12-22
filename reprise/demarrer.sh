#!/bin/bash
# Démarre la plateforme sur le Mac à partir d'une archive.
# Usage : ./reprise/demarrer.sh <archive.tar>
#   DOMAINE=….localhost dans .env : répétition, rien ne sort du Mac.
#   Vrai domaine : attend que le DNS pointe sur le relais avant de lancer Caddy.
set -euo pipefail
cd "$(dirname "$0")/.."
DEBUT=$(date +%s)
[ "$(uname)" = Darwin ] || { echo "À lancer sur le Mac, pas sur un serveur."; exit 1; }
AR="${1:-}"; [ -f "$AR" ] || { echo "Usage : $0 <archive.tar>"; exit 1; }
[ -f .env ] || { echo ".env manque : recrée-le depuis le gestionnaire de mots de passe."; exit 1; }
DOMAINE=$(grep '^DOMAINE=' .env | cut -d= -f2-)
APPS=$(tar tf "$AR" | sed -n 's/^\([a-z0-9]*\)\.dump$/\1/p')
for A in $APPS; do
  [ -f "apps/$A.env" ] || { echo "apps/$A.env manque : recrée-le depuis le gestionnaire de mots de passe."; exit 1; }
  [ "$(grep '^DOMAINE=' "apps/$A.env" | cut -d= -f2-)" = "$DOMAINE" ] || { echo "DOMAINE différent dans .env et apps/$A.env"; exit 1; }
done
docker info >/dev/null 2>&1 || { echo "Docker ne tourne pas : ouvre Docker Desktop."; exit 1; }
if docker ps -a --format '{{.Names}}' | grep -qxE "postgres|caddy" || docker volume inspect plateforme_pgdata >/dev/null 2>&1; then
  echo "Une plateforme existe déjà dans le Docker de ce Mac. Lance d'abord ./reprise/nettoyer-mac.sh"; exit 1
fi
C="docker compose -f compose.yaml -f reprise/compose.mac.yaml"

echo "1/4 Postgres"
$C up -d --quiet-pull postgres
until docker exec postgres pg_isready -q -U postgres -h 127.0.0.1; do sleep 1; done
# Les comptes. « role "postgres" already exists » est normal, toute autre erreur arrête la reprise.
E=$(tar xOf "$AR" comptes.sql | docker exec -i postgres psql -U postgres -q 2>&1 | grep ERROR | grep -v 'role "postgres" already exists' || true)
[ -z "$E" ] || { echo "$E"; exit 1; }

echo "2/4 Bases"
for A in $APPS; do ./sauvegarde/restaurer.sh "$AR" "$A" "$A"; done

if [[ "$DOMAINE" != *.localhost ]]; then
  IP=$(ssh -G asrv | awk '$1 == "hostname" {print $2}')
  PREMIERE=$(echo "$APPS" | head -1)
  echo "3/4 DNS : attente de $PREMIERE-api.$DOMAINE -> asrv (Ctrl+C pour abandonner)"
  # Sans ça, Let's Encrypt échouerait et bloquerait les certificats pendant une heure.
  until [ "$(dig +short "$PREMIERE-api.$DOMAINE" @1.1.1.1 | tail -1)" = "$IP" ]; do sleep 10; done
else
  echo "3/4 DNS : répétition locale, rien à faire"
fi

echo "4/4 Caddy et applis"
$C up -d --quiet-pull caddy
sleep 2
for A in $APPS; do ./nouvelle-appli.sh "$A" | tail -1; done
echo "Plateforme prête sur le Mac en $(($(date +%s) - DEBUT)) s"
