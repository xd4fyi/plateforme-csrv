#!/bin/bash
# Efface la plateforme du Docker de ce Mac, DONNÉES COMPRISES. Refuse de tourner sur un serveur.
set -euo pipefail
cd "$(dirname "$0")/.."
[ "$(uname)" = Darwin ] || { echo "Interdit ici : ce script efface les données."; exit 1; }
echo "Dans le Docker de ce Mac :"; docker ps -a --format '  {{.Names}} ({{.Status}})'
read -rp "Effacer la plateforme et ses données de CE MAC ? Tape EFFACER : " R
[ "$R" = EFFACER ] || { echo "Annulé"; exit 1; }
for E in apps/*.env; do [ -f "$E" ] || continue; A=$(basename "$E" .env); docker compose -p "$A" --env-file "$E" -f apps/compose.yaml down; done
docker compose down --volumes
