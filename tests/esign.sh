#!/bin/bash
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# Test fuer esign: gueltige Signatur, zweite Signatur daneben, und bei jedem
# Fehler Exitcode ungleich 0 und unveraendertes Manifest.
#
#   tests/esign.sh [esign]        braucht ecdsautils
set -o errexit -o nounset -o pipefail

HIER="$(cd "$(dirname "$0")" && pwd)"
ESIGN="${1:-$HIER/../esign}"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT

FEHLER=0
pruefe () {
  if [ "$2" = "$3" ]; then echo "OK      $1"
  else echo "FEHLER  $1: ist \"$2\", erwartet \"$3\""; FEHLER=$(( FEHLER + 1 )); fi
}
gueltig () { # <pub> <manifest>: Zahl der gueltigen Signaturen
  local N=0 S
  sed '/^---$/,$d' "$2" > "$T/oben"
  while read -r S; do
    if ecdsaverify -p "$1" -s "$S" "$T/oben" 2>/dev/null; then N=$(( N + 1 )); fi
  done < <(sed '1,/^---$/d' "$2")
  echo "$N"
}
K1="$(ecdsakeygen -s)"; P1="$(ecdsakeygen -p <<< "$K1")"
K2="$(ecdsakeygen -s)"; P2="$(ecdsakeygen -p <<< "$K2")"
M="$T/stable.manifest"
printf 'BRANCH=stable\nPRIORITY=0\n\nmodell 1 abc 12 datei.bin\n' > "$M"; chmod 640 "$M"

RC=0; "$ESIGN" "$K1" "$M" || RC=$?
pruefe "erste Signatur" "$RC/$(gueltig "$P1" "$M")" 0/1
RC=0; "$ESIGN" "$K2" "$M" || RC=$?
pruefe "zweite Signatur, erste bleibt" "$RC/$(gueltig "$P1" "$M")/$(gueltig "$P2" "$M")" 0/1/1
pruefe "genau eine Trennzeile" "$(grep -c '^---$' "$M")" 1
pruefe "Dateirechte bleiben" "$(stat -c %a "$M")" 640

VORHER="$(sha256sum < "$M")"
fall () { # <name> <befehl...>: muss scheitern, Manifest unveraendert
  local NAME="$1" RC=0; shift
  timeout 10 "$@" </dev/null >/dev/null 2>&1 || RC=$?
  local GLEICH=ja; [ "$(sha256sum < "$M")" = "$VORHER" ] || GLEICH=nein
  pruefe "$NAME" "$([ "$RC" -ne 0 ] && echo scheitert || echo rc0)/$GLEICH" scheitert/ja
}
for ART in false true; do
  sed "s#/usr/bin/ecdsasign#$ART#" "$ESIGN" > "$T/esign-$ART"; chmod +x "$T/esign-$ART"
done
fall "ecdsasign scheitert"            "$T/esign-false" "$K1" "$M"
fall "ecdsasign ohne Ausgabe"         "$T/esign-true" "$K1" "$M"
fall "unbrauchbarer Schluessel"       "$ESIGN" kein-schluessel "$M"
fall "Schluessel leer, ein Argument"  "$ESIGN" "$M"
fall "Manifest fehlt"                 "$ESIGN" "$K1" "$T/gibtsnicht"

if [ "$FEHLER" -ne 0 ]; then echo "$FEHLER Fehler"; exit 1; fi
echo "alle Faelle bestanden"
