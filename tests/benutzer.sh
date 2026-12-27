#!/bin/bash
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# Test fuer die Benutzerpruefung in build.sh: Der Bau startet nur als der
# Benutzer, dem der Checkout der Konfiguration gehoert, nie als root, und
# schreibt vor dem Abbruch nichts.
#
#   tests/benutzer.sh [build.sh]
#
# Die Faelle mit root brauchen unshare und User-Namespaces, sonst werden sie
# uebersprungen. "root" ist darin nur die uid 0 des Namespace.
set -o errexit -o nounset -o pipefail

HIER="$(cd "$(dirname "$0")" && pwd)"
BUILD_SH="$(realpath "${1:-$HIER/../build.sh}")"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
[ "$(id -u)" != 0 ] || { echo "uebersprungen: laeuft selbst als root"; exit 0; }

sed -n '/^build_user_problem ()$/,/^}$/p' "$BUILD_SH" > "$T/fn"
[ -s "$T/fn" ] || { echo "FEHLER  Funktion nicht gefunden"; exit 1; }
. "$T/fn"

FEHLER=0
pruefe () {
  case "$2" in
    $3) echo "OK      $1" ;;
    *)  echo "FEHLER  $1: \"$2\""; FEHLER=$(( FEHLER + 1 )) ;;
  esac
}

W="$T/w mit leerzeichen"
mkdir -p "$W/templates" "$W/patches"
SANDBOX_DIR="$W"
pruefe "eigenes Verzeichnis ohne .git" "$(build_user_problem)" ""
mkdir "$W/.git"
pruefe "eigener Checkout" "$(build_user_problem)" ""
rmdir "$W/.git"; echo "gitdir: /woanders" > "$W/.git"
pruefe "eigener Worktree (.git ist eine Datei)" "$(build_user_problem)" ""
SANDBOX_DIR=/usr
pruefe "Baum gehoert root" "$(build_user_problem)" "/usr gehoert root. Der Bau laeuft nicht als root*"
# Fremder Eigentuemer und echter root lassen sich ohne root nur nachstellen.
SANDBOX_DIR="$W"
pruefe "Baum gehoert einem anderen Benutzer" \
  "$(stat () { echo build; }; SANDBOX_DIR=/usr; build_user_problem)" \
  "/usr gehoert build, nicht $(id -un). Als build starten."
pruefe "root auf dem Baum von build" \
  "$(stat () { echo build; }; id () { echo 0; }; build_user_problem)" \
  "build.sh laeuft nicht als root.*gehoert build, als build starten."

# Ganzes Skript in einer Kopie, damit nichts in den echten Checkout schreibt.
mkdir "$T/bs"; cp "$BUILD_SH" "$T/bs/build.sh"; chmod +x "$T/bs/build.sh"
lauf () { ( cd "$W" && "$@" "$T/bs/build.sh" $OPT b.conf t.conf d.conf 2>&1 || true ); }
stand () { ( cd "$T" && find bs "$W" | LC_ALL=C sort ); }

OPT=""
pruefe "als Eigentuemer kommt der Lauf bis zur Konfiguration" "$(lauf env)" "*b.conf*"
if unshare -Ur true 2>/dev/null; then
  rm -f "$T/bs/.last-config-dir"
  VORHER="$(stand)"
  pruefe "root bricht ab" "$(lauf unshare -Ur)" "*nicht als root*"
  OPT="--detach"
  pruefe "root bricht auch mit --detach ab" "$(lauf unshare -Ur)" "*nicht als root*"
  pruefe "vor dem Abbruch nichts geschrieben" "$(stand)" "$VORHER"
else
  echo "uebersprungen: root-Faelle, keine User-Namespaces"
fi

[ "$FEHLER" = 0 ] || { echo "$FEHLER Fehler"; exit 1; }
echo "Alle Faelle bestanden."
