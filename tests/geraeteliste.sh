#!/bin/bash
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# Test fuer die Geraeteliste: scripts/geraeteliste.py und die beiden Funktionen
# in build.sh, an einem nachgestellten Gluon-Baum mit zwei Targets.
#
#   tests/geraeteliste.sh [build.sh]
#
# Braucht python3 und lua5.1 (oder LUA=<pfad>).
set -o errexit -o nounset -o pipefail

HIER="$(cd "$(dirname "$0")" && pwd)"
BUILD_SH="${1:-$HIER/../build.sh}"
BUILDSYS_DIR="$(cd "$HIER/.." && pwd)"
LUA="${LUA:-$(command -v lua5.1)}"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT

for FN in device_list_part record_device_list write_device_list; do
  sed -n "/^$FN ()\$/,/^}\$/p" "$BUILD_SH" > "$T/fn"
  [ -s "$T/fn" ] || { echo "FEHLER  $FN nicht gefunden"; exit 1; }
  cat "$T/fn" >> "$T/fn.sh"
done
. "$T/fn.sh"

FEHLER=0
pruefe () {
  if [ "$2" = "$3" ]; then echo "OK      $1"
  else echo "FEHLER  $1: ist \"$2\", erwartet \"$3\""; FEHLER=$(( FEHLER + 1 )); fi
}

SANDBOX_DIR="$T/w"; SBRANCH=26010100bro; BUILD_TARGETS=( ath79-generic x86-64 )
G="$SANDBOX_DIR/gluon"; I="$SANDBOX_DIR/images/running/m/s"
mkdir -p "$G/targets" "$G/openwrt/tmp" "$G/openwrt/staging_dir/hostpkg/bin" \
         "$I"/{sysupgrade,factory,site} "$SANDBOX_DIR/docs"
ln -s "$LUA" "$G/openwrt/staging_dir/hostpkg/bin/lua"
echo 'Kopf {VERSION}' > "$SANDBOX_DIR/docs/geraeteliste-kopf.md"

cat > "$G/targets/ath79-generic" <<'LUA'
local X = { 'egal' }
packages { 'foo' }
config('BAR', true)
include 'gemeinsam.inc'
device('netgear-ex6150', 'netgear_ex6150', { factory = false })
device('netgear-ex6150v2', 'netgear_ex6150v2', { broken = true, packages = X })
device('acme-plus+', 'acme_plus', {})
device('nicht-gebaut', 'nicht_gebaut')
LUA
echo "defaults { factory_ext = '.img' }" > "$G/targets/gemeinsam.inc"
echo "device('x86-64', 'generic', { factory = false })" > "$G/targets/x86-64"

cat > "$G/openwrt/tmp/.targetinfo" <<'INFO'
Target: ath79/tiny
Target-Profile: DEVICE_netgear_ex6150
Target-Profile-Name: Falsches Target
@@
Target: ath79/generic
Target-Profile: DEVICE_netgear_ex6150
Target-Profile-Name: Netgear EX6150
Target-Profile: DEVICE_netgear_ex6150v2
Target-Profile-Name: Belkin B1 (NETGEAR EX6150 v2)
Target-Profile: DEVICE_netgear_ex6150v2
Target-Profile-Name: NETGEAR EX6150 v2
Target-Profile: DEVICE_acme_plus
Target-Profile-Name: NETGEAR Plus|Eins
@@
Target: x86/64
Target-Profile: DEVICE_generic
Target-Profile-Name: Generic x86/64
@@
INFO
for N in netgear-ex6150v2 acme-plus+; do : > "$I/sysupgrade/gluon-s-$SBRANCH-$N-sysupgrade.bin"; done
: > "$I/sysupgrade/gluon-s-$SBRANCH-x86-64-sysupgrade.img.gz"
printf 'BRANCH=broken\n\nacme-plus+ %s abc 1 x.bin\nx86-64 %s abc 1 y.img.gz\n' "$SBRANCH" "$SBRANCH" \
  > "$I/sysupgrade/broken.manifest"
L="$I/site/geraete-$SBRANCH.md"

record_device_list ath79-generic m s > "$T/aus"
pruefe "nur gebaute Geraete" "$(cat "$T/aus")" "  Geraeteliste ath79-generic: 2 Geraete"
write_device_list "$I/site" broken m s > "$T/aus"
pruefe "fehlendes Target: Meldung" "$(cat "$T/aus")" "Geraeteliste: Angaben zu x86-64 fehlen, keine Liste geschrieben."
pruefe "fehlendes Target: keine Liste" "$([ -e "$L" ] && echo da || echo keine)" keine

record_device_list x86-64 m s > /dev/null
write_device_list "$I/site" broken m s > /dev/null
pruefe "Kopf mit Version" "$(grep -c "^Kopf $SBRANCH\$" "$L")" 1
pruefe "Zahlen" "$(grep -o '^4 Modelle, 3 Images' "$L")" "4 Modelle, 3 Images"
pruefe "ohne Manifest-Eintrag, broken" "$(grep '^| EX6150' "$L")" "| EX6150 v2 | kein Auto-Update, eingeschränkt | ath79-generic |"
pruefe "baugleiches Modell" "$(grep '^| B1' "$L")" "| B1 | baugleich mit NETGEAR EX6150 v2, kein Auto-Update, eingeschränkt | ath79-generic |"
pruefe "Pluszeichen im Image, Strich im Namen" "$(grep '^| Plus' "$L")" "| Plus/Eins |  | ath79-generic |"
pruefe "x86 mit eigenem Namen" "$(grep '^| 64 Bit' "$L")" "| 64 Bit |  | x86-64 |"
pruefe "anderes Target bleibt aussen vor" "$(grep -c Falsches "$L" || true)" 0

rm "$G/openwrt/tmp/.targetinfo"
record_device_list x86-64 m s > "$T/aus" 2>/dev/null
pruefe "Fehler haelt den Bau nicht auf" "$?/$(tail -1 "$T/aus")" "0/  Geraeteliste x86-64: fehlgeschlagen, uebersprungen."

[ "$FEHLER" = 0 ] && echo "Alle Pruefungen bestanden." || { echo "$FEHLER Fehler"; exit 1; }
