#!/bin/bash
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# Test fuer scripts/ovl-enter.sh: ein Befehl laeuft im Overlay als eigene UID,
# und ein chown unter fakeroot gelingt dort. Ohne FAKEROOTDONTTRYCHOWN kaeme
# EINVAL durch, daran scheiterte am 25.12.2026 package/install mit apk.
#
#   tests/ovl-enter.sh        braucht unshare, fakeroot, User-Namespaces
set -o errexit -o nounset -o pipefail

HIER="$(cd "$(dirname "$0")" && pwd)"
for W in unshare fakeroot; do
  command -v "$W" >/dev/null 2>&1 || { echo "uebersprungen: $W fehlt"; exit 0; }
done
unshare -Urm true 2>/dev/null || { echo "uebersprungen: keine User-Namespaces"; exit 0; }

TMP="$(mktemp -d)"
trap 'chmod -R u+rwx "$TMP" 2>/dev/null; rm -rf "$TMP"' EXIT
mkdir -p "$TMP/gold" "$TMP/w/lower" "$TMP/w/upper" "$TMP/w/work"
echo golden > "$TMP/gold/datei"

OUT="$(unshare -Urm "$HIER/../scripts/ovl-enter.sh" \
         "$TMP/gold" "$TMP/w" "$TMP/gold" "$(id -u)" "$(id -g)" \
         bash -c '
           echo "uid=$(id -u)"
           fakeroot bash -c "chown 0:0 \"\$1\" && chown 123:456 \"\$1\" && stat -c eigner=%u:%g \"\$1\"" _ "$1"
         ' _ "$TMP/gold/datei" 2>&1)" || true

FEHLER=0
for ERW in "uid=$(id -u)" "eigner=123:456"; do
  if grep -qx -- "$ERW" <<<"$OUT"; then echo "ok   $ERW"; else echo "FEHLT $ERW"; FEHLER=1; fi
done
[ "$(cat "$TMP/gold/datei")" = golden ] || { echo "golden tree veraendert"; FEHLER=1; }
(( FEHLER == 0 )) || printf '%s\n' "$OUT"
exit "$FEHLER"
