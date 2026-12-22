#!/bin/bash
# Sauvegarde toutes les bases, garde une copie locale 24 h et l'envoie sur le serveur de sauvegarde.
# Lancé toutes les 20 minutes par plateforme-sauvegarde.timer (utilisateur opc, sur csrv).
# SAUVEGARDE_SSH=aucun : garde seulement la copie locale (sur le Mac, pendant une reprise).
set -euo pipefail
cd "$(dirname "$0")/.."
umask 077
export COPYFILE_DISABLE=1                      # macOS : pas de fichiers parasites dans l'archive
DEST="${SAUVEGARDE_SSH:-sauvegarde-asrv}"      # alias défini dans ~/.ssh/config
LOCAL=backups
mkdir -p "$LOCAL"

# Une seule sauvegarde à la fois.
exec 9>"$LOCAL/.verrou"
! command -v flock >/dev/null || flock -n 9 || { echo "Une sauvegarde est déjà en cours"; exit 1; }

NOM=$(date -u +%Y-%m-%d_%H%M%S)
TMP=$(mktemp -d "$LOCAL/.encours.XXXXXX")
trap 'rm -rf "$TMP"' EXIT

# 1. Une copie par base (format compressé de pg_dump), plus les comptes Postgres.
BASES=$(docker exec postgres psql -U postgres -tAc "SELECT datname FROM pg_database WHERE NOT datistemplate AND datname NOT IN ('postgres') AND datname !~ '_(essai|avant_[0-9]+|retour_[0-9]+)\$' ORDER BY 1")
docker exec postgres pg_dumpall -U postgres --globals-only > "$TMP/comptes.sql"
for B in $BASES; do
  docker exec postgres pg_dump -U postgres -Fc "$B" > "$TMP/$B.dump"
  # Relit le sommaire : un fichier tronqué ou illisible fait échouer la sauvegarde ici.
  docker exec -i postgres pg_restore -l < "$TMP/$B.dump" > /dev/null
done

# 2. Une seule archive, mise en place seulement quand elle est complète.
tar -C "$TMP" -cf "$TMP/archive" comptes.sql $(for B in $BASES; do echo "$B.dump"; done)
mv "$TMP/archive" "$LOCAL/$NOM.tar"
SOMME=$(sha256sum "$LOCAL/$NOM.tar" | cut -d' ' -f1)

# 3. Envoi. Le serveur recalcule la somme et refuse l'archive si elle est abîmée.
[ "$DEST" = aucun ] || ssh -o BatchMode=yes -o ConnectTimeout=20 "$DEST" "$SOMME" < "$LOCAL/$NOM.tar"

# 4. Ménage local : 24 h. Fait en dernier, donc jamais si l'envoi échoue.
find "$LOCAL" -maxdepth 1 -name '*.tar' -mmin +1440 -delete
echo "OK $NOM : $(echo $BASES | wc -w) base(s), $(wc -c < "$LOCAL/$NOM.tar" | tr -d ' ') octets"
