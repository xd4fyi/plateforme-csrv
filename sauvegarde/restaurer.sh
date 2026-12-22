#!/bin/bash
# Restaure UNE base depuis une archive, dans une base NEUVE : n'écrase jamais rien.
# Usage : ./sauvegarde/restaurer.sh <archive.tar> <base> [base_cible]
#   Par défaut, base_cible = <base>_essai : c'est l'exercice de restauration.
set -euo pipefail
umask 077
AR="${1:-}"; BASE="${2:-}"; CIBLE="${3:-${BASE}_essai}"
[ -f "$AR" ] && [[ "$BASE" =~ ^[a-z][a-z0-9_]*$ && "$CIBLE" =~ ^[a-z][a-z0-9_]*$ ]] || { echo "Usage : $0 <archive.tar> <base> [base_cible]"; exit 1; }
PSQL="docker exec -i postgres psql -U postgres -v ON_ERROR_STOP=1 -q"
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
tar -C "$TMP" -xf "$AR" "$BASE.dump"

[ -z "$($PSQL -tAc "SELECT 1 FROM pg_database WHERE datname='$CIBLE'" </dev/null)" ] || { echo "La base $CIBLE existe déjà : je n'y touche pas."; exit 1; }
$PSQL -c "CREATE DATABASE $CIBLE" -c "REVOKE ALL ON DATABASE $CIBLE FROM PUBLIC" </dev/null
docker exec -i postgres pg_restore -U postgres --exit-on-error --single-transaction -d "$CIBLE" < "$TMP/$BASE.dump"

echo "Base $CIBLE restaurée depuis $(basename "$AR"). Lignes par table :"
$PSQL -d "$CIBLE" -tA -F ' : ' </dev/null -c "
  SELECT format('%s.%s', schemaname, relname),
         (xpath('/row/n/text()', query_to_xml(format('SELECT count(*) AS n FROM %I.%I', schemaname, relname), false, true, '')))[1]
  FROM pg_stat_user_tables WHERE schemaname = 'public' OR relname = 'users' ORDER BY 1"
