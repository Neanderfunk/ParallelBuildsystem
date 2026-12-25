#!/bin/bash
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# Test fuer build_host_tools aus build.sh (Funktion wird herausgeloest), mit
# einem make, das nur seine Argumente notiert:
#   - frischer Baum: ein Aufruf fuer das Host-Lua, mit der richtigen Job-Zahl
#   - Lua vorhanden: kein Aufruf
#   - make scheitert: Warnung, der Lauf geht weiter
#
#   tests/host-werkzeuge.sh [build.sh]
set -o errexit -o nounset -o pipefail

HIER="$(cd "$(dirname "$0")" && pwd)"
BUILD_SH="${1:-$HIER/../build.sh}"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT

sed -n "/^build_host_tools ()\$/,/^}\$/p" "$BUILD_SH" > "$T/fn.sh"
[ -s "$T/fn.sh" ] || { echo "FEHLER  build_host_tools nicht gefunden"; exit 1; }
. "$T/fn.sh"
net_retry () { eval "$2"; }
make () { echo "$*" >> "$T/aufrufe"; return "$MAKE_RC"; }

FEHLER=0
pruefe () {
  if [ "$2" = "$3" ]; then echo "OK      $1"
  else echo "FEHLER  $1: ist \"$2\", erwartet \"$3\""; FEHLER=$(( FEHLER + 1 )); fi
}

LUA="openwrt/staging_dir/hostpkg/bin/lua"
mkdir -p "$T/gluon"; cd "$T/gluon"
MAKE_RC=0 MAKE_J_VAL=5 MAKE_J_FACTOR=2

build_host_tools "GLUON_SITEDIR=/x" > /dev/null
pruefe "frischer Baum: Aufruf mit MAKE_J_VAL" "$(cat "$T/aufrufe")" \
       "$LUA -j 5 --output-sync=recurse GLUON_SITEDIR=/x"

: > "$T/aufrufe"; MAKE_J_VAL=0
build_host_tools "" > /dev/null
pruefe "MAKE_J_VAL=0: Kerne x Faktor" "$(grep -oE -- '-j [0-9]+' "$T/aufrufe")" \
       "-j $(( $(getconf _NPROCESSORS_ONLN) * 2 ))"

: > "$T/aufrufe"; MAKE_RC=2
AUS="$(build_host_tools "")"
pruefe "make scheitert: Warnung, kein Abbruch" "$(grep -c '^Warnung:' <<< "$AUS")" 1

: > "$T/aufrufe"; mkdir -p "${LUA%/*}"; printf '#!/bin/sh\n' > "$LUA"; chmod +x "$LUA"
build_host_tools ""
pruefe "Lua vorhanden: kein Aufruf" "$(wc -l < "$T/aufrufe")" 0

(( FEHLER == 0 )) || exit 1
echo "Alles in Ordnung."
