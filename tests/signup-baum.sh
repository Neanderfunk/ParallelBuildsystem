#!/bin/bash
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# Test fuer scripts/signup-alle --multi: welches Bauverzeichnis gilt? Der Lauf
# endet jeweils vor dem Hochladen, weil weder Schluessel noch Terminal da sind.
#
#   tests/signup-baum.sh [signup-alle]
set -o errexit -o nounset -o pipefail

HIER="$(cd "$(dirname "$0")" && pwd)"
SKRIPT="${1:-$HIER/../scripts/signup-alle}"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
for B in firmware2025.1.x-multi:stable firmware2026.1.x-multi:broken; do
  for V in ffnef-multi ffnef-multi-key; do
    D="$T/${B%:*}/images/images-100/multidomain/$V/sysupgrade"
    mkdir -p "$D" "$T/${B%:*}/images/images-100/packages"
    echo manifest > "$D/${B#*:}.manifest"
  done
done
mkdir -p "$T/ParallelBuildsystem" "$T/firmware2026.1.x"

FEHLER=0
pruefe () { # <name> <verzeichnis> <erwartet> [optionen]
  local NAME="$1" ORT="$2" SOLL="$3" IST; shift 3
  # Der Abbruch wegen des fehlenden Schluessels ist gewollt, daher "|| true".
  IST="$(cd "$ORT" && { env -u ecdk -u SIGNUP_IMAGES SIGNUP_HEIM="$T" \
    bash "$SKRIPT" --multi "$@" </dev/null 2>&1 || true; } \
    | sed -n 's/^Bau: \(.*\), Ziel.*/\1/p')"
  if [ "$IST" = "$SOLL" ]; then echo "OK      $NAME"
  else echo "FEHLER  $NAME: ist \"$IST\", erwartet \"$SOLL\""; FEHLER=$(( FEHLER + 1 )); fi
}
A="firmware2025.1.x-multi/images-100, Branch stable"
N="firmware2026.1.x-multi/images-100, Branch broken"
pruefe "im Baum von 2026.1" "$T/firmware2026.1.x-multi" "$N"
pruefe "tiefer im Baum von 2026.1" "$T/firmware2026.1.x-multi/images" "$N"
pruefe "im Baum von 2025.1" "$T/firmware2025.1.x-multi" "$A"
pruefe "ausserhalb: Vorgabe" "$T/ParallelBuildsystem" "$A"
pruefe "Baum ohne -multi: Vorgabe" "$T/firmware2026.1.x" "$A"
pruefe "--baum geht vor" "$T/firmware2026.1.x-multi" "$A" --baum firmware2025.1.x-multi

if [ "$FEHLER" -ne 0 ]; then echo "$FEHLER Fehler"; exit 1; fi
echo "alle Faelle bestanden"
