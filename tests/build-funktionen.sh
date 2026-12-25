#!/bin/bash
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# Test fuer zwei Teile von build.sh, die Funktionen werden herausgeloest:
#   - build_fingerprint und fingerprint_details bemerken eine geaenderte,
#     neue oder entfernte patchrepos.local
#   - report_kernel_versions legt Kernel- und Treiberversionen beim Bau ab,
#     write_build_info nimmt sie auf, auch wenn bin/targets danach weg ist
#   - check_gluon_pin meldet "gepinnt" nur, wenn der Pin auch wirkt
#
#   tests/build-funktionen.sh [build.sh]
set -o errexit -o nounset -o pipefail

HIER="$(cd "$(dirname "$0")" && pwd)"
BUILD_SH="${1:-$HIER/../build.sh}"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT

for FN in fingerprint_patchrepos_local fingerprint_apk_key build_fingerprint fingerprint_details \
          explain_fingerprint_change report_kernel_versions write_build_info \
          check_gluon_pin; do
  sed -n "/^$FN ()\$/,/^}\$/p" "$BUILD_SH" > "$T/fn"
  [ -s "$T/fn" ] || { echo "FEHLER  $FN nicht gefunden"; exit 1; }
  cat "$T/fn" >> "$T/fn.sh"
done
abort () { echo "abort: $*" >&2; exit 1; }
. "$T/fn.sh"

FEHLER=0
pruefe () {
  if [ "$2" = "$3" ]; then echo "OK      $1"
  else echo "FEHLER  $1: ist \"$2\", erwartet \"$3\""; FEHLER=$(( FEHLER + 1 )); fi
}

# --- Fingerabdruck ----------------------------------------------------------
SANDBOX_DIR="$T/w"; mkdir -p "$SANDBOX_DIR"/{templates/a,patches}
echo x > "$SANDBOX_DIR/templates/a/x"; echo y > "$SANDBOX_DIR/patches/y"
for F in b t d s; do echo "$F" > "$SANDBOX_DIR/$F.conf"; done
BUILD_CONF_FILE="$SANDBOX_DIR/b.conf"; TARGETS_CONF_FILE="$SANDBOX_DIR/t.conf"
DOMAINS_CONF_FILE="$SANDBOX_DIR/d.conf"; SITES_FILE="$SANDBOX_DIR/s.conf"
BUILD_ORDER=domain; BUILD_TARGETS=(ath79-generic); ALL_SITE_TEMPLATE_NAMES=(m)
unset PATCHREPOS_LOCAL_FILE
OHNE="$(build_fingerprint)"
PATCHREPOS_LOCAL_FILE="$SANDBOX_DIR/patchrepos.local"
echo COMMIT=alt > "$PATCHREPOS_LOCAL_FILE"
ALT="$(build_fingerprint)"; fingerprint_details > "$T/alt"
pruefe "gleiche Eingaben, gleicher Fingerabdruck" "$(build_fingerprint)" "$ALT"
pruefe "neue patchrepos.local bemerkt" "$([ "$OHNE" != "$ALT" ] && echo ja || echo nein)" ja
echo COMMIT=neu > "$PATCHREPOS_LOCAL_FILE"
pruefe "neuer Pin bemerkt" "$([ "$(build_fingerprint)" != "$ALT" ] && echo ja || echo nein)" ja
pruefe "Meldung nennt die Datei" "$(explain_fingerprint_change "$T/alt")" "  geaendert: patchrepos.local"
pruefe "Inhalt steht nicht in der Detailliste" "$(fingerprint_details | grep -c COMMIT || true)" 0

# --- Kernelversionen --------------------------------------------------------
GLUON_DIR="$SANDBOX_DIR/gluon"; TARGETS=(ath79-generic mediatek-filogic x86-64)
BIN="$GLUON_DIR/openwrt/bin/targets"
mkdir -p "$BIN/ath79/generic" "$BIN/mediatek/filogic" "$BIN/ramips/mt7621"
printf 'base-files - 1\nkernel - 6.6.1-r1\nkmod-ath9k - 6.6.1.9-r1\n' > "$BIN/ath79/generic/a.manifest"
printf 'kernel - 6.6.1-r1\nkmod-mt7915e - 6.6.1.7-r1\n' > "$BIN/mediatek/filogic/b.manifest"
printf 'kernel - 5.0.0-alt\n' > "$BIN/ramips/mt7621/c.manifest"
for Z in "${TARGETS[@]}"; do report_kernel_versions "$Z" m s >/dev/null; done
# Der Worker verwirft sein Overlay samt bin/targets.
mv "$GLUON_DIR" "$T/weg"

get_human_friendly_elapsed_time () { ELAPSED_TIME_STR=0; }
print_origin () { :; }
SITE_SECONDS_FILE="$T/keine"; SBRANCH=1sta; BUILD_START_EPOCH=0
BUILD_COMMAND_LINE=test; ALL_SITE_CODES=(s)
write_build_info "$T" stable m s >/dev/null
IST="$(sed -n '/^Kernel und WLAN-Treiber/,/^$/p' "$T/build-info.txt" | sed 1d | tr -s ' \n' ' ')"
pruefe "build-info nennt Versionen aller Targets" "$IST" \
  " kernel - 6.6.1-r1 kmod-ath9k - 6.6.1.9-r1 kmod-mt7915e - 6.6.1.7-r1 "

# --- Gluon-Pin --------------------------------------------------------------
GLUON_DIR="$T/pin"; git init -q -b zweig "$GLUON_DIR"
G=(git -C "$GLUON_DIR" -c user.name=t -c user.email=t@localhost)
"${G[@]}" commit -q --allow-empty -m eins; GLUON_COMMIT="$(git -C "$GLUON_DIR" rev-parse HEAD)"
"${G[@]}" commit -q --allow-empty -m zwei
git -C "$GLUON_DIR" update-ref refs/remotes/origin/zweig HEAD
pin () { GITRESET="$1" WORKERS="$2" check_gluon_pin zweig 2>&1 | cut -d' ' -f1,2; }
pruefe "Pin mit GITRESET=true"                "$(pin true 1)"  "Gluon gepinnt"
pruefe "Pin parallel (golden tree setzt neu)" "$(pin false 4)" "Gluon gepinnt"
pruefe "Pin ohne GITRESET, Baum woanders"     "$(pin false 1)" "WARNUNG: GLUON_COMMIT"
git -C "$GLUON_DIR" checkout -q "$GLUON_COMMIT"
pruefe "Pin ohne GITRESET, Baum steht darauf" "$(pin false 1)" "Gluon steht"

if [ "$FEHLER" -ne 0 ]; then echo "$FEHLER Fehler"; exit 1; fi
echo "alle Faelle bestanden"
