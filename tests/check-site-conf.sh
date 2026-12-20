#!/bin/bash
#
# Prueft, ob die Lua-Dateien der Site-Templates syntaktisch in Ordnung sind:
#
#   site.conf                 wird eingelesen und als JSON ausgegeben
#   domains/*.conf            Multidomain: wird als Lua-Tabelle uebersetzt
#   image-customization.lua   wird uebersetzt (nicht ausgefuehrt, die
#                             DSL-Funktionen gibt es nur im Gluon-Kontext)
#
# Das ist ein Vorabcheck in Sekunden, kein Ersatz fuer Gluon: Gluon prueft die
# site.conf bei jedem "make" ueber CheckSite/check-site.lua semantisch gegen
# die Regeln der Pakete. Hier geht es nur darum, einen Tippfehler zu finden,
# bevor "make update" eine halbe Stunde laeuft.
#
# Aufruf aus dem Konfigurationsverzeichnis (dem mit templates/), so wie
# build.sh es tut:  <buildsystem>/tests/check-site-conf.sh [--optional]
#
# --optional: fehlt ein Lua-Interpreter, wird nur gewarnt statt abgebrochen.
# Das nutzt build.sh, damit ein Build-Host ohne System-Lua nicht am Vorabcheck
# scheitert. Ohne die Option ist ein fehlender Interpreter ein Fehler - sonst
# meldet der Check gruen, ohne etwas geprueft zu haben.

set -o nounset
set -o pipefail

OPTIONAL=false
case "${1-}" in
  --optional) OPTIONAL=true ;;
  '') ;;
  *) echo "Aufruf: $0 [--optional]" >&2; exit 1 ;;
esac

SCRIPT_DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" && pwd )"
if [ ! -d templates ]; then
  echo "check-site-conf.sh: kein templates/ in $PWD - aus dem Konfigurationsverzeichnis aufrufen." >&2
  exit 1
fi

# Farben nur, wenn die Ausgabe auf einem Terminal landet - in einem Log stoeren
# die Escape-Sequenzen.
if [ -t 1 ]; then
  GREEN=$'\e[32m'; RED=$'\e[31m\e[1m'; RESET=$'\e[0m'
else
  GREEN=''; RED=''; RESET=''
fi

log_ok  () { echo "${GREEN}${*}${RESET}"; }
log_err () { echo "${RED}${*}${RESET}" >&2; }

# Nicht /usr/bin/lua hardcoden: der Interpreter heisst je nach Distribution
# anders (lua, lua5.4 ... lua5.1).
LUA=""
for candidate in lua lua5.4 lua5.3 lua5.2 lua5.1; do
  if command -v "$candidate" >/dev/null 2>&1; then
    LUA="$candidate"
    break
  fi
done
if [ -z "$LUA" ]; then
  if [ "$OPTIONAL" = true ]; then
    log_err "Kein Lua-Interpreter gefunden - Vorabcheck der site.conf uebersprungen."
    exit 0
  fi
  log_err "Kein Lua-Interpreter gefunden (gesucht: lua, lua5.4 ... lua5.1)."
  exit 1
fi
# Ohne "head": das schliesst die Pipe und kann dem Schreiber SIGPIPE
# bescheren. sed beendet sich nach der ersten Zeile selbst.
echo "Lua: $($LUA -v 2>&1 | sed -n '1p;1q')"

# Nur echte Verzeichnisse pruefen. Templates koennen Symlinks auf ein und
# dasselbe Verzeichnis sein (Single-Domain-Linien: 01_vel -> 05_mon); ueber
# "templates/*" wuerde derselbe Inhalt sonst mehrfach geprueft.
declare -i checked=0
declare -i failed=0

while read -r template; do
  echo "--- $template"

  if [ -f "$template/site.conf" ]; then
    checked+=1
    if output="$(GLUON_SITEDIR="$template" "$LUA" "$SCRIPT_DIR/site_config.lua" 2>&1)"; then
      log_ok "    site.conf: in Ordnung ($(printf '%s' "$output" | wc -c) Byte JSON)"
    else
      failed+=1
      log_err "    site.conf: FEHLER"
      printf '%s\n' "$output" | sed 's/^/      /' >&2
    fi
  else
    log_err "    site.conf fehlt"
    failed+=1
  fi

  if [ -f "$template/image-customization.lua" ]; then
    checked+=1
    if output="$("$LUA" -e "assert(loadfile('$template/image-customization.lua'))" 2>&1)"; then
      log_ok "    image-customization.lua: in Ordnung"
    else
      failed+=1
      log_err "    image-customization.lua: FEHLER"
      printf '%s\n' "$output" | sed 's/^/      /' >&2
    fi
  fi

  # Multidomain: jede domains/<code>.conf ist eine Lua-Tabelle wie site.conf.
  # Gluon liest sie mit vorangestelltem "return"; genauso hier, nur uebersetzt.
  for domain in "$template"/domains/*.conf; do
    [ -f "$domain" ] || continue
    checked+=1
    if output="$("$LUA" -e "local f=assert(io.open('$domain')); local s=f:read('*a'); f:close(); assert((loadstring or load)('return ' .. s, '$domain'))" 2>&1)"; then
      :
    else
      failed+=1
      log_err "    domains/$(basename "$domain"): FEHLER"
      printf '%s\n' "$output" | sed 's/^/      /' >&2
    fi
  done
  if compgen -G "$template/domains/*.conf" >/dev/null; then
    log_ok "    domains/*.conf: $(ls "$template"/domains/*.conf | wc -l) Dateien geprueft"
  fi

  # Auch Teile, die image-customization.lua per include() nachlaedt (Gluon ab
  # 2025.1). include() kennt keine Unterverzeichnisse, die Teile liegen also
  # flach daneben; geprueft wird jede weitere .lua-Datei im Template. Ein
  # Syntaxfehler dort fiele sonst erst im Bau auf, in luasrcdiet und mit
  # entsprechend unklarer Meldung.
  for part in "$template"/*.lua; do
    [ -f "$part" ] || continue
    [ "$(basename "$part")" = image-customization.lua ] && continue
    checked+=1
    if output="$("$LUA" -e "assert(loadfile('$part'))" 2>&1)"; then
      log_ok "    $(basename "$part"): in Ordnung"
    else
      failed+=1
      log_err "    $(basename "$part"): FEHLER"
      printf '%s\n' "$output" | sed 's/^/      /' >&2
    fi
  done
done < <(find templates -mindepth 1 -maxdepth 1 -type d | sort)

echo
if (( failed > 0 )); then
  log_err "$failed von $checked Pruefungen fehlgeschlagen."
  exit 1
fi
log_ok "Alle $checked Pruefungen bestanden."
