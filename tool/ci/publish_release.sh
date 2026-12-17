#!/usr/bin/env bash
# Publie une version téléchargeable sur GitHub, ou la complète si elle existe
# déjà (création réussie, envoi d'un fichier interrompu). Trois essais : une
# erreur passagère de l'API ne doit pas priver le téléphone de sa version.
#
# Le 17 décembre, les APK étaient construits mais leur publication a échoué
# sans que la cause se lise : appelé par tool/ci/run.sh, l'échec final
# remonte désormais en annotation.
#
# Usage : bash tool/ci/publish_release.sh tag titre fichier-de-notes fichier...
set -uo pipefail

if [ "$#" -lt 4 ]; then
  echo "Usage : bash tool/ci/publish_release.sh tag titre notes fichier..." >&2
  exit 64
fi

tag=$1
title=$2
notes=$3
shift 3

for attempt in 1 2 3; do
  if gh release view "$tag" >/dev/null 2>&1; then
    gh release upload "$tag" "$@" --clobber && exit 0
  else
    gh release create "$tag" "$@" --title "$title" --notes-file "$notes" && exit 0
  fi
  echo "Essai $attempt : publication impossible."
  [ "$attempt" -lt 3 ] && sleep $((attempt * 20))
done
exit 1
