#!/bin/bash
# Prueft scripts/bau: Linie, Zweigpruefung, --targets, Pull. Ohne Netz und
# ohne Bau: build.sh ist ein Stub, der seine Argumente ausgibt.
set -u
HIER="$(cd "$(dirname "$0")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf -- "$T"' EXIT
export GIT_CONFIG_GLOBAL="$T/gitconfig" GIT_CONFIG_NOSYSTEM=1
git config --file "$T/gitconfig" user.name test
git config --file "$T/gitconfig" user.email test@example.org
FEHLER=0

repo () # <name> <zweig>: Origin und Checkout aus $T/neu
{
  git init -q -b "$2" "$T/neu" && git -C "$T/neu" add -A 2>/dev/null
  cp -r "$T/inhalt/." "$T/neu/"; git -C "$T/neu" add -A; git -C "$T/neu" commit -qm eins
  git clone -q --bare "$T/neu" "$T/$1.git"; git clone -q "$T/$1.git" "$T/$1"
  mv "$T/neu" "$T/$1.quelle"; git -C "$T/$1.quelle" remote add origin "$T/$1.git"
}

mkdir -p "$T/inhalt/scripts"; cp "$HIER/scripts/bau" "$T/inhalt/scripts/"
printf '#!/bin/bash\necho "BUILD $PWD $*"\n' > "$T/inhalt/build.sh"; chmod +x "$T/inhalt/build.sh"
repo buildsys main
rm -r "$T/inhalt"; mkdir -p "$T/inhalt/templates/common"
echo PACKAGES_NEANDERFUNK_COMMIT=abc > "$T/inhalt/templates/common/modules"
touch "$T/inhalt/"{build.conf,targets.conf,targets-probe.conf}
repo k25 v2025.1.x; repo k26 v2026.1.x

# fall <name> <rc> <muster> <verzeichnis> <argumente...>
fall ()
{
  local NAME="$1" RC="$2" MUSTER="$3" DIR="$4" AUS IST; shift 4
  AUS="$(BAU_MULTI_DIR="$DIR" "$T/buildsys/scripts/bau" "$@" 2>&1 </dev/null)"; IST=$?
  if [ "$IST" = "$RC" ] && grep -qF -- "$MUSTER" <<<"$AUS"; then echo "ok      $NAME"
  else echo "FEHLER  $NAME (rc=$IST, erwartet $RC, Muster: $MUSTER)"; sed 's/^/        /' <<<"$AUS"; FEHLER=1; fi
}

A="--resume-if-unchanged build.conf"
fall "broken, Vorgabe 2025.1"      0 "BUILD $T/k25 $A targets.conf domains-multi-bro.conf" "$T/k25" broken
fall "stable, Vorgabe 2025.1"      0 "BUILD $T/k25 $A targets.conf domains-multi.conf"     "$T/k25" stable
fall "broken 2026.1"               0 "BUILD $T/k26 $A targets.conf domains-multi-bro.conf" "$T/k26" broken 2026.1
fall "Linie zuerst"                0 "BUILD $T/k26 $A targets.conf domains-multi.conf"     "$T/k26" 2026.1 stable
fall "--targets"                   0 "$A targets-probe.conf domains-multi-bro.conf"        "$T/k26" broken 2026.1 --targets targets-probe.conf
fall "--neu"                       0 "--restart build.conf targets.conf"                   "$T/k26" broken 2026.1 --neu
fall "falscher Zweig"              1 "erwartet ist v2026.1.x"                              "$T/k25" broken 2026.1
fall "falscher Zweig umgekehrt"    1 "erwartet ist v2025.1.x"                              "$T/k26" broken
fall "Target-Datei fehlt"          1 "gibt es nicht"                                       "$T/k26" broken 2026.1 --targets nix.conf
fall "--targets ohne Wert"         1 "braucht einen Dateinamen"                            "$T/k26" broken 2026.1 --targets
fall "zwei Linien"                 1 "Nur eine Linie"                                      "$T/k26" broken 2026.1 2025.1
fall "Sackgasse mit Linie"         1 "nur fuer broken und stable"                          "$T/k26" sackgasse 2026.1
fall "unbekanntes Argument"        1 "Unbekanntes Argument"                                "$T/k26" broken 2026
fall "Verzeichnis fehlt"           1 "kein Git-Checkout"                                   "$T/nix" broken 2026.1
for R in k26 buildsys; do
  echo neu > "$T/$R.quelle/neu"; git -C "$T/$R.quelle" add -A; git -C "$T/$R.quelle" commit -qm "zwei-$R"
  git -C "$T/$R.quelle" push -q origin HEAD
done
fall "--ohne-pull laesst den Stand" 0 "--ohne-pull: Stand wird nicht geholt" "$T/k26" broken 2026.1 --ohne-pull
[ -e "$T/k26/neu" ] && { echo "FEHLER  --ohne-pull hat gepullt"; FEHLER=1; }
fall "Pull holt neuen Stand"       0 "zwei-k26"                                            "$T/k26" broken 2026.1
echo x >> "$T/k26/build.conf"
fall "lokale Aenderung"            1 "Lokale Aenderungen"                                  "$T/k26" broken 2026.1
[ "$FEHLER" = 0 ] && echo "alle Faelle bestanden"
exit "$FEHLER"
