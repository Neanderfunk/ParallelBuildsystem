#!/bin/bash
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# Test fuer scripts/signup und scripts/signup-alle bei Ctrl-C mitten im
# Hochladen: der Lauf endet mit 130, auf dem Server liegt kein halbes Archiv
# unter dem endgueltigen Namen, und der naechste Start laedt es noch einmal
# hoch. Unterschreiben, 7z, scp und ssh sind Attrappen, der Server ist ein
# Verzeichnis.
#
#   tests/signup-abbruch.sh [verzeichnis mit signup und signup-alle]
set -o errexit -o nounset -o pipefail

HIER="$(cd "$(dirname "$0")" && pwd)"
QUELLE="${1:-$HIER/../scripts}"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin" "$T/server" "$T/tmp"

sed "s#/usr/bin/sign#$T/bin/sign#; s#/usr/bin/7z#$T/bin/7z#" "$QUELLE/signup" > "$T/bin/signup"
cp "$QUELLE/signup-alle" "$T/bin/signup-alle"
for V in ffnef-multi ffnef-multi-key; do
  D="$T/images/images-100/multidomain/$V"
  mkdir -p "$D/sysupgrade"
  echo manifest > "$D/sysupgrade/stable.manifest"
  head -c 200000 /dev/urandom > "$D/img.bin"
done
mkdir -p "$T/images/images-100/packages" "$T/images/images-100/opkg-1"
head -c 200000 /dev/urandom > "$T/images/images-100/packages/p"
head -c 200000 /dev/urandom > "$T/images/images-100/opkg-1/o"

printf '#!/bin/bash\nexit 0\n' > "$T/bin/sign"
cat > "$T/bin/7z" <<'X'
#!/bin/bash
while [ "$1" != A ]; do shift; done
A="$2"; shift 2; tar cf "$A" "$@"
X
cat > "$T/bin/ssh" <<X
#!/bin/bash
cd "$T/server" && exec bash -c "\${@: -1}"
X
# Uebertraegt erst die Haelfte; liegt die Datei "langsam" da, haengt es dann.
cat > "$T/bin/scp" <<X
#!/bin/bash
Q="\${@: -2:1}"; Z="\${@: -1}"; Z="\${Z#*:}"
[ "\$Z" != . ] || Z="\$(basename "\$Q")"
N=\$(( \$(stat -c %s "\$Q") / 2 ))
head -c "\$N" "\$Q" > "$T/server/\$Z"
if [ -e "$T/langsam" ]; then touch "$T/haengt"; sleep 20; fi
cat "\$Q" > "$T/server/\$Z"
X
chmod +x "$T/bin/"*

export PATH="$T/bin:$PATH" SIGNUP_IMAGES="$T/images" SIGNUP_TMP="$T/tmp" ecdk=x
FEHLER=0
pruefe () {
  if [ "$2" = "$3" ]; then echo "OK      $1"
  else echo "FEHLER  $1: ist \"$2\", erwartet \"$3\""; FEHLER=$(( FEHLER + 1 )); fi
}

touch "$T/langsam"
# Eigene Prozessgruppe, Ctrl-C geht wie am Terminal an alle darin. python3,
# weil bash Hintergrundjobs SIGINT ignorieren laesst.
RC="$(python3 - "$T" <<'X'
import os, signal, subprocess, sys, time
t = sys.argv[1]
def vor():
    os.setsid(); signal.signal(signal.SIGINT, signal.default_int_handler)
p = subprocess.Popen([t + "/bin/signup-alle", "--multi"], preexec_fn=vor,
                     stdin=subprocess.DEVNULL, stdout=open(t + "/lauf1", "w"),
                     stderr=subprocess.STDOUT)
for _ in range(100):
    if os.path.exists(t + "/haengt"): break
    time.sleep(0.1)
os.killpg(p.pid, signal.SIGINT)
try:
    print(p.wait(timeout=5))
except subprocess.TimeoutExpired:
    os.killpg(p.pid, signal.SIGKILL); print("laeuft weiter")
X
)"
pruefe "Ctrl-C beendet signup-alle" "$RC" 130
pruefe "kein halbes Archiv unter dem endgueltigen Namen" "$(find "$T/server" -name '*.7z' | wc -l)" 0
pruefe "lokales Archiv weggeraeumt" "$(find "$T/tmp" -type f | wc -l)" 0

rm "$T/langsam"
RC=0; "$T/bin/signup-alle" --multi > "$T/lauf2" 2>&1 || RC=$?
pruefe "zweiter Start laeuft durch" "$RC" 0
pruefe "alle vier Archive oben" "$(find "$T/server" -name '*.7z' | wc -l)" 4
pruefe "keine Teilstuecke uebrig" "$(find "$T/server" -name '*.teil' | wc -l)" 0
HEIL=0
for A in "$T/server/"*.7z; do if tar tf "$A" >/dev/null 2>&1; then HEIL=$(( HEIL + 1 )); fi; done
pruefe "alle Archive vollstaendig" "$HEIL" 4

RC=0; "$T/bin/signup-alle" --multi > "$T/lauf3" 2>&1 || RC=$?
pruefe "dritter Start ueberspringt alles" "$RC/$(grep -c uebersprungen "$T/lauf3" || true)" 0/4

if [ "$FEHLER" -ne 0 ]; then echo "$FEHLER Fehler"; exit 1; fi
echo "alle Faelle bestanden"
