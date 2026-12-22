#!/bin/bash
# Relie les ports du relais (asrv) à la plateforme du Mac, et empêche le Mac de dormir.
# À laisser ouvert pendant toute la reprise. Se reconnecte tout seul. Ctrl+C pour arrêter.
trap 'echo; echo "Tunnel fermé"; exit 0' INT TERM
while true; do
  echo "$(date +%H:%M:%S) tunnel ouvert vers ${RELAIS:=asrv}"
  caffeinate -ims ssh -N -o ExitOnForwardFailure=yes -o ServerAliveInterval=15 -o ServerAliveCountMax=3 -o ConnectTimeout=15 \
    -R 127.0.0.1:10080:127.0.0.1:80 -R 127.0.0.1:10443:127.0.0.1:443 "$RELAIS"
  echo "$(date +%H:%M:%S) tunnel coupé, nouvel essai dans 5 s"
  sleep 5
done
