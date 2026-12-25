#!/bin/bash
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# Test fuer die Weiche GOLDEN_COMPILE in build_parallel aus build.sh: die
# Funktion wird herausgeloest, prepare, Bauschritte und Worker sind Attrappen,
# die nur protokollieren. Geprueft wird, wann prepare und golden laufen,
# was im Fingerabdruck steht, wo die Quellen geladen werden (im prepare oder
# je Worker), ob openwrt/dl vor den Workern dasteht und ob prepare.log zum
# golden tree gesichert und in Laeufen ohne prepare zurueckgeholt wird.
#
#   tests/golden-compile.sh        braucht bash
set -o errexit -o nounset -o pipefail

HIER="$(cd "$(dirname "$0")" && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

grep '^GOLDEN_PREPARE_LOG_FILE_NAME=' "$HIER/../build.sh" > "$TMP/fn.sh" \
  || { echo "GOLDEN_PREPARE_LOG_FILE_NAME nicht gefunden"; exit 1; }
for FN in golden_prepare_log_save golden_prepare_log_restore build_parallel; do
  sed -n "/^$FN ()\$/,/^}\$/p" "$HIER/../build.sh" >> "$TMP/fn.sh"
  grep -q "^$FN ()" "$TMP/fn.sh" || { echo "$FN nicht gefunden"; exit 1; }
done

FEHLER=0
# lauf name modus fp-vorher erwartetes-protokoll erwarteter-fp [kopie-vorher]
# kopie-vorher: Inhalt der Kopie von prepare.log beim golden tree, "-" = keine.
# Erwartet wird danach in assembled/prepare.log und in der Kopie dasselbe:
# "neu" (von der Attrappe) nach einem prepare, sonst der Inhalt der Kopie.
lauf () {
  local NAME="$1" MODUS="$2" VORHER="$3" ERW_LOG="$4" ERW_FP="$5" KOPIE="${6:-alt}"
  local D="$TMP/$RANDOM"; mkdir -p "$D"
  [ "$VORHER" = "-" ] || echo "$VORHER" > "$D/golden.fingerprint"
  [ "$KOPIE" = "-" ] || echo "$KOPIE" > "$D/golden.prepare.log"
  local LOG FP PLOG ERW_PLOG="$KOPIE/$KOPIE"
  [[ "$ERW_LOG" != prepare* ]] || ERW_PLOG="neu/neu"
  # Protokoll der Attrappen ueber fd 3, die Meldungen von build_parallel weg
  LOG="$(bash -c '
    set -o errexit -o nounset -o pipefail
    . "'"$TMP"'/fn.sh"
    OVL_DIR="'"$D"'"; GOLDEN_FP_FILE="$OVL_DIR/golden.fingerprint"; GLUON_DIR="$OVL_DIR/gluon"; SANDBOX_DIR="$OVL_DIR"
    GOLDEN_COMPILE="'"$MODUS"'"; BUILD_PHASE=build
    ALL_SITE_GLUON_BRANCHES=(main); BUILD_TARGETS=(t1 t2)
    golden_fingerprint () { echo abc123; }
    run_prepare () { printf "prepare(reset=%s,clean=%s,dl=%s) " "$GITRESET" "$MAKECLEAN" "${DOWNLOAD_IN_WORKER:-prepare}" >&3
                      mkdir -p "$SANDBOX_DIR/assembled"; echo neu > "$SANDBOX_DIR/assembled/prepare.log"; }
    run_build_step () { printf "golden:%s/%s:%s " "$1" "$2" "$BUILD_PHASE" >&3; }
    status_clear () { :; }
    write_run_origin () { :; }
    apk_key_install () { APK_DA=ja; }
    run_parallel () { [ "${APK_DA:-}" = ja ] || printf "ohne-apk-schluessel " >&3
                      [ -d "$GLUON_DIR/openwrt/dl" ] && printf "parallel" >&3 || printf "parallel-ohne-dl" >&3; }
    build_parallel >/dev/null
  ' 3>&1)"
  FP="$(cat "$D/golden.fingerprint" 2>/dev/null || echo -)"
  PLOG="$(cat "$D/assembled/prepare.log" 2>/dev/null || echo -)/$(cat "$D/golden.prepare.log" 2>/dev/null || echo -)"
  if [ "$LOG" = "$ERW_LOG" ] && [ "$FP" = "$ERW_FP" ] && [ "$PLOG" = "$ERW_PLOG" ]; then
    echo "OK      $NAME"
  else
    echo "FEHLER  $NAME"
    echo "        Ablauf     ist: $LOG"; echo "               erwartet: $ERW_LOG"
    echo "        Fingerabdr ist: $FP";  echo "               erwartet: $ERW_FP"
    echo "        prepare.log ist (Lauf/Kopie): $PLOG, erwartet: $ERW_PLOG"
    FEHLER=$(( FEHLER + 1 ))
  fi
}

G="prepare(reset=true,clean=true,dl=prepare) golden:0/0:golden golden:0/1:golden parallel"
P="prepare(reset=true,clean=true,dl=true) parallel"

lauf "golden, kein Baum"                 true  -                 "$G"       "abc123"
lauf "golden, Baum aktuell"              true  "abc123"          "parallel" "abc123"
lauf "golden, Baum veraltet"             true  "alt999"          "$G"       "abc123"
lauf "golden, nur vorbereitet -> neu"    true  "abc123 prepared" "$G"       "abc123"
lauf "je Target, kein Baum"              false -                 "$P"       "abc123 prepared"
lauf "je Target, vorbereitet aktuell"    false "abc123 prepared" "parallel" "abc123 prepared"
lauf "je Target, durchgebaut aktuell"    false "abc123"          "parallel" "abc123"
lauf "je Target, Baum veraltet"          false "alt999"          "$P"       "abc123 prepared"
lauf "je Target, alt vorbereitet"        false "alt999 prepared" "$P"       "abc123 prepared"
lauf "je Target, aktuell, keine Kopie"   false "abc123 prepared" "parallel" "abc123 prepared" -

if [ "$FEHLER" -ne 0 ]; then echo "$FEHLER Fehler"; exit 1; fi
echo "alle Faelle bestanden"
