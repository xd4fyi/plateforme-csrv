#!/bin/bash
# À lancer sur csrv. Remplace les bases par celles d'une archive faite sur le Mac.
# Les anciennes bases sont RENOMMÉES en <appli>_avant_<date>, jamais effacées.
# Usage : ./reprise/revenir.sh <archive.tar>
set -euo pipefail
cd "$(dirname "$0")/.."
[ "$(uname)" = Linux ] || { echo "À lancer sur csrv."; exit 1; }
AR="${1:-}"; [ -f "$AR" ] || { echo "Usage : $0 <archive.tar>"; exit 1; }
APPS=$(tar tf "$AR" | sed -n 's/^\([a-z0-9]*\)\.dump$/\1/p'); S=$(date +%m%d%H%M)
for A in $APPS; do [ -f "apps/$A.env" ] || { echo "apps/$A.env manque"; exit 1; }; done
PSQL="docker exec -i postgres psql -U postgres -v ON_ERROR_STOP=1 -q"
for A in $APPS; do
  echo "== $A"
  # Restaure d'abord à côté : si l'archive est mauvaise, l'ancienne base n'a pas bougé.
  ./sauvegarde/restaurer.sh "$AR" "$A" "${A}_retour_$S"
  docker stop "$A-auth" "$A-rest" >/dev/null 2>&1 || true
  $PSQL -c "ALTER DATABASE $A RENAME TO ${A}_avant_$S" </dev/null
  $PSQL -c "ALTER DATABASE ${A}_retour_$S RENAME TO $A" </dev/null
  # nouvelle-appli.sh remet les droits PUIS redémarre Auth et API : dans l'autre ordre, l'API reste en erreur 503.
  ./nouvelle-appli.sh "$A" | tail -1
done
echo "Retour terminé. Anciennes bases gardées : *_avant_$S"
