#!/bin/bash
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# Test fuer generated_templates_problem in build.sh (die Funktion wird
# herausgeloest): Passt templates/<name>.sha256 nicht zu Eingaben und Ergebnis,
# gibt es einen Mangel, sonst nichts.
#
#   tests/erzeugte-vorlagen.sh [build.sh]
set -o errexit -o nounset -o pipefail

HIER="$(cd "$(dirname "$0")" && pwd)"
BUILD_SH="${1:-$HIER/../build.sh}"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT

sed -n '/^generated_templates_problem ()$/,/^}$/p' "$BUILD_SH" > "$T/fn"
[ -s "$T/fn" ] || { echo "FEHLER  Funktion nicht gefunden"; exit 1; }
. "$T/fn"

FEHLER=0
pruefe () {
  case "$2" in
    $3) echo "OK      $1" ;;
    *)  echo "FEHLER  $1: \"$2\""; FEHLER=$(( FEHLER + 1 )) ;;
  esac
}

SANDBOX_DIR="$T/w mit leerzeichen"
mkdir -p "$SANDBOX_DIR/templates/common" "$SANDBOX_DIR/templates/multi"
cd "$SANDBOX_DIR"
echo ein > templates/common/site.conf
echo aus > templates/multi/site.conf
pruefe "ohne Pruefsummendatei kein Mangel" "$(generated_templates_problem)" ""
sha256sum templates/common/site.conf templates/multi/site.conf > templates/multi.sha256
cd /
pruefe "alles passt" "$(generated_templates_problem)" ""
echo neu >> "$SANDBOX_DIR/templates/common/site.conf"
pruefe "Eingabe geaendert" "$(generated_templates_problem)" "*templates/multi/:*Erzeugen: templates/common/site.conf. Neu*"
echo ein > "$SANDBOX_DIR/templates/common/site.conf"
echo hand >> "$SANDBOX_DIR/templates/multi/site.conf"
pruefe "Ergebnis von Hand geaendert" "$(generated_templates_problem)" "*Erzeugen: templates/multi/site.conf. Neu*"
rm "$SANDBOX_DIR/templates/multi/site.conf"
pruefe "Datei fehlt" "$(generated_templates_problem)" "*Erzeugen: templates/multi/site.conf. Neu*"
echo kaputt > "$SANDBOX_DIR/templates/multi.sha256"
pruefe "Pruefsummendatei unlesbar" "$(generated_templates_problem)" "*unlesbar*"

[ "$FEHLER" = 0 ] || { echo "$FEHLER Fehler"; exit 1; }
echo "Alle Faelle bestanden."
