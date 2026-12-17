#!/usr/bin/env bash
# Exécute une commande de la CI et la relance quand elle échoue pour une
# raison de réseau : dépôt Maven saturé (« 429 Too Many Requests »),
# téléchargement coupé, délai dépassé. Une vraie erreur de compilation, elle,
# n'est pas relancée : elle remonte tout de suite, en annotation, par
# tool/ci/run.sh.
#
# Le 24 novembre, deux APK de suite n'ont pas été construits : Maven Central
# refusait les téléchargements de Gradle (429), et le téléphone n'a pas pu
# être testé avec la dernière version.
#
# Usage : bash tool/ci/retry_network.sh "Titre de l'étape" commande [arguments...]
set -uo pipefail

if [ "$#" -lt 2 ]; then
  echo "Usage : bash tool/ci/retry_network.sh \"Titre\" commande [arguments...]" >&2
  exit 64
fi

title=$1
shift
here=$(cd "$(dirname "$0")" && pwd)
log=$(mktemp)
attempts=3

for attempt in $(seq 1 "$attempts"); do
  "$@" 2>&1 | tee "$log"
  status=${PIPESTATUS[0]}
  if [ "$status" -eq 0 ]; then
    rm -f "$log"
    exit 0
  fi
  if [ "$attempt" -lt "$attempts" ] &&
    grep -Eq 'status code (429|5[0-9][0-9])|Too Many Requests|Could not GET|Could not HEAD|Read timed out|Connect timed out|Connection reset|downloading artifacts from the network|Remote host terminated' "$log"; then
    wait=$((attempt * 90))
    echo "Essai $attempt : échec dû au réseau. Nouvel essai dans $wait s."
    sleep "$wait"
    continue
  fi
  break
done

# Dernier échec : sa cause, en annotation, comme toute autre étape.
bash "$here/run.sh" "$title" bash -c 'cat "$1"; exit "$2"' _ "$log" "$status"
final=$?
rm -f "$log"
exit "$final"
