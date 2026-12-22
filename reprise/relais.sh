#!/bin/bash
# À lancer sur asrv. Ouvre ou ferme le relais : ports 80 et 443 -> tunnel venant du Mac.
# asrv transmet les octets sans les déchiffrer. Usage : sudo ./relais.sh ouvrir|fermer|etat
set -euo pipefail
case "${1:-}" in
  ouvrir)
    for P in 80 443; do
      printf '[Unit]\nDescription=Relais port %s\n[Socket]\nListenStream=0.0.0.0:%s\n[Install]\nWantedBy=sockets.target\n' $P $P > /etc/systemd/system/relais-$P.socket
      printf '[Unit]\nDescription=Relais port %s vers le tunnel du Mac\nRequires=relais-%s.socket\nAfter=relais-%s.socket\n[Service]\nDynamicUser=yes\nExecStart=/lib/systemd/systemd-socket-proxyd 127.0.0.1:10%03d\n' $P $P $P $P > /etc/systemd/system/relais-$P.service
    done
    systemctl daemon-reload
    systemctl enable --now relais-80.socket relais-443.socket
    echo "Relais ouvert";;
  fermer)
    systemctl disable --now relais-80.socket relais-443.socket
    systemctl stop relais-80.service relais-443.service
    echo "Relais fermé";;
  etat) systemctl is-active relais-80.socket relais-443.socket || true;;
  *) echo "Usage : sudo $0 ouvrir|fermer|etat"; exit 1;;
esac
