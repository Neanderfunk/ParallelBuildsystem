#!/bin/bash
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# Test fuer den apk-Schluessel und die Paketfeeds in build.sh, die Funktionen
# werden herausgeloest:
#   - apk_key_problem nennt jeden Mangel am konfigurierten Paar
#   - apk_key_install legt es in den Baum, laesst ein passendes unberuehrt und
#     ersetzt ein fremdes; ein Baum ohne apk bleibt, wie er ist
#   - ein anderer Schluessel aendert den Fingerabdruck
#   - der private Teil erscheint in keiner Ausgabe
#   - collect_opkg_feeds nimmt opkg- und apk-Feeds mit
#
#   tests/apk-schluessel.sh [build.sh]
set -o errexit -o nounset -o pipefail

HIER="$(cd "$(dirname "$0")" && pwd)"
BUILD_SH="${1:-$HIER/../build.sh}"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT

for FN in apk_key_problem fingerprint_apk_key apk_key_install collect_opkg_feeds; do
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
enthaelt () {
  case "$2" in *"$3"*) echo "OK      $1" ;;
    *) echo "FEHLER  $1: \"$2\" ohne \"$3\""; FEHLER=$(( FEHLER + 1 )) ;; esac
}
gleich () { if cmp -s -- "$1" "$2"; then echo ja; else echo nein; fi; }

SANDBOX_DIR="$T/w"; GLUON_DIR="$SANDBOX_DIR/gluon"; OW="$GLUON_DIR/openwrt"
mkdir -p "$SANDBOX_DIR/buildkeys" "$OW" "$T/s"
paar () {
  ( umask 077; openssl ecparam -name prime256v1 -genkey -noout -out "$T/s/$1.pem" )
  openssl ec -in "$T/s/$1.pem" -pubout 2>/dev/null > "$SANDBOX_DIR/buildkeys/$1.pub.pem"
}
paar a; paar b

# --- Pruefung ---------------------------------------------------------------
APK_PUBKEY_FILE=""; APK_SIGNKEY_FILE=""
pruefe "nichts konfiguriert ist kein Mangel" "$(apk_key_problem)" ""
APK_SIGNKEY_FILE="$T/s/a.pem"
enthaelt "nur privater Teil gesetzt" "$(apk_key_problem)" "APK_PUBKEY_FILE"
APK_PUBKEY_FILE=a.pub.pem; APK_SIGNKEY_FILE=""
enthaelt "privater Teil nicht gesetzt" "$(apk_key_problem)" "build.local.conf"
APK_SIGNKEY_FILE="s/a.pem"
enthaelt "relativer Pfad" "$(apk_key_problem)" "absoluter Pfad"
APK_SIGNKEY_FILE="$T/s/fehlt.pem"
enthaelt "Datei fehlt" "$(apk_key_problem)" "fehlt.pem"
APK_SIGNKEY_FILE="$T/s/a.pem"; chmod 640 "$APK_SIGNKEY_FILE"
enthaelt "zu offene Rechte" "$(apk_key_problem)" "chmod 600"
chmod 600 "$APK_SIGNKEY_FILE"
pruefe "passendes Paar" "$(apk_key_problem)" ""
APK_SIGNKEY_FILE="$T/s/b.pem"
enthaelt "fremder privater Teil" "$(apk_key_problem)" "gehoert nicht zu"
echo kaputt > "$T/s/k.pem"; chmod 600 "$T/s/k.pem"; APK_SIGNKEY_FILE="$T/s/k.pem"
enthaelt "unlesbarer privater Teil" "$(apk_key_problem)" "gehoert nicht zu"
APK_PUBKEY_FILE=c.pub.pem
enthaelt "oeffentlicher Teil fehlt" "$(apk_key_problem)" "c.pub.pem"

# --- Fingerabdruck ----------------------------------------------------------
APK_PUBKEY_FILE=""; pruefe "ohne Schluessel keine Zeile" "$(fingerprint_apk_key)" ""
APK_PUBKEY_FILE=a.pub.pem; FA="$(fingerprint_apk_key)"
APK_PUBKEY_FILE=b.pub.pem; FB="$(fingerprint_apk_key)"
pruefe "anderer Schluessel, anderer Fingerabdruck" "$([ "$FA" != "$FB" ] && echo ja || echo nein)" ja

# --- Einbau -----------------------------------------------------------------
APK_PUBKEY_FILE=a.pub.pem; APK_SIGNKEY_FILE="$T/s/a.pem"
echo 'BUILD_KEY=$(TOPDIR)/key-build' > "$OW/rules.mk"
enthaelt "Baum ohne apk: Hinweis" "$(apk_key_install)" "kennt kein apk"
pruefe "Baum ohne apk: nichts abgelegt" "$(ls "$OW")" "rules.mk"

echo 'BUILD_KEY_APK_SEC=$(TOPDIR)/private-key.pem' >> "$OW/rules.mk"
AUS="$(apk_key_install 2>&1)"
pruefe "privater Teil im Baum"     "$(gleich "$T/s/a.pem" "$OW/private-key.pem")" ja
pruefe "oeffentlicher Teil im Baum" "$(gleich "$SANDBOX_DIR/buildkeys/a.pub.pem" "$OW/public-key.pem")" ja
pruefe "Rechte im Baum" "$(stat -c %a "$OW/private-key.pem")" 600
pruefe "oeffentlicher Teil nicht aelter" "$([ "$OW/private-key.pem" -nt "$OW/public-key.pem" ] && echo aelter || echo ok)" ok
# Eine Zeile aus der Mitte des privaten Teils darf nirgends auftauchen.
GEHEIM="$(sed -n 2p "$T/s/a.pem")"
pruefe "privater Teil nicht in der Ausgabe" "$(grep -cF -- "$GEHEIM" <<<"$AUS" || true)" 0

touch -d '2020-01-01' "$OW/private-key.pem" "$OW/public-key.pem"
apk_key_install >/dev/null
pruefe "passendes Paar bleibt unberuehrt" "$(date -r "$OW/public-key.pem" +%Y)" 2020
APK_PUBKEY_FILE=b.pub.pem; APK_SIGNKEY_FILE="$T/s/b.pem"; apk_key_install >/dev/null
pruefe "fremdes Paar wird ersetzt" "$(gleich "$T/s/b.pem" "$OW/private-key.pem")" ja

APK_PUBKEY_FILE=""; APK_SIGNKEY_FILE=""
pruefe "ohne Konfiguration bleibt ein vorhandenes Paar" \
  "$(apk_key_install 2>&1; gleich "$T/s/b.pem" "$OW/private-key.pem")" ja
rm "$OW/private-key.pem" "$OW/public-key.pem"
enthaelt "ohne Konfiguration: Warnung" "$(apk_key_install 2>&1)" "WARNUNG"
pruefe "ohne Konfiguration: gueltiges Paar" \
  "$(openssl pkey -in "$OW/private-key.pem" -pubout | cmp -s - "$OW/public-key.pem" && echo ja)" ja
pruefe "erzeugter Schluessel nur fuer den Benutzer" "$(stat -c %a "$OW/private-key.pem")" 600

# --- Paketfeeds -------------------------------------------------------------
ALL_SITE_GLUON_BRANCHES=(v2026.1.x); SBRANCH=1bro
P="$OW/bin/packages/mips_24kc"; mkdir -p "$P"/{gluon,base,leer}
echo x > "$P/gluon/packages.adb"; echo x > "$P/gluon/a.apk"
echo x > "$P/base/Packages.gz"; echo x > "$P/leer/b.apk"
collect_opkg_feeds ath79-generic >/dev/null
Z="$SANDBOX_DIR/images/running/opkg-2026.1.x/gluon-1bro/ath79/generic"
pruefe "Feeds mit Index eingesammelt, ohne nicht" "$(ls "$Z" | tr '\n' ' ')" "base gluon "
pruefe "apk-Paket liegt neben dem Index" "$(ls "$Z/gluon" | tr '\n' ' ')" "a.apk packages.adb "
pruefe "kein privater Schluessel unter images/" \
  "$(grep -rl 'PRIVATE KEY' "$SANDBOX_DIR/images" | wc -l)" 0

if [ "$FEHLER" -ne 0 ]; then echo "$FEHLER Fehler"; exit 1; fi
echo "alle Faelle bestanden"
