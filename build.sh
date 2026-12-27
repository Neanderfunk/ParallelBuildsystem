#!/bin/bash

# Copyright (c) 2018 R. Diez - Licensed under the GNU AGPLv3

set -o errexit
set -o nounset
set -o pipefail
set -o errtrace  # ERR-Trap gilt auch in Funktionen und Subshells

# Freier Platz in MB unter SANDBOX_DIR, oder leer, wenn df nichts liefert.
#
# Gemessen wird am Sandbox-Verzeichnis: dort liegen Gluon-Baum, images/,
# assembled/ und .overlays/. Liegt eines davon per Symlink auf einer anderen
# Platte, sieht diese Pruefung das nicht.
disk_free_mb ()
{
  df -Pm -- "${SANDBOX_DIR:-.}" 2>/dev/null | awk 'NR == 2 { print $4 }'
}

# Sagt es laut, wenn die Platte praktisch voll ist. Die eigentliche Meldung
# ("No space left on device") steht sonst irgendwo weiter oben zwischen den
# Error- und Leaving-directory-Zeilen von make -j - und im Parallelbetrieb im
# Log eines Workers, das auf derselben vollen Platte womoeglich selbst nicht
# mehr geschrieben werden konnte. Gemessen am 10.09. mit einem kleinen tmpfs:
# die Abbruchmeldung nannte nur Exitcode und Zeile, nie die Ursache.
report_disk_if_full ()
{
  local FREI
  FREI="$(disk_free_mb)" || true
  if [ -n "$FREI" ] && (( FREI < ${DISK_FULL_MB:-1024} )); then
    echo "  PLATTE VOLL: unter ${SANDBOX_DIR:-.} sind nur noch $FREI MB frei - sehr wahrscheinlich die Ursache (No space left on device)." >&2
  fi
}

# Sagt beim Abbruch, woran es lag. Ohne das endet der Bau seit der
# Fehlererkennung wortlos mit einem Exitcode - genau das war frueher das
# Problem, nur eine Ebene hoeher.
on_error ()
{
  local -i EXIT_CODE="$?"
  local SIGNAL_HINT=""
  # Mit errtrace loest schon ein "return N" in einer Funktion den Trap aus und
  # dann noch einmal deren Aufruf. Die Meldung beim Aufrufer ist die
  # aussagekraeftige, die hier waere doppelt.
  case "$BASH_COMMAND" in
    return\ *) return 0 ;;
  esac
  if (( EXIT_CODE > 128 )); then
    SIGNAL_HINT=" (Signal $(( EXIT_CODE - 128 )): $(kill -l $(( EXIT_CODE - 128 )) 2>/dev/null || echo unbekannt))"
  fi
  echo >&2
  echo "build.sh: Abbruch mit Exitcode $EXIT_CODE$SIGNAL_HINT" >&2
  echo "  Zeile ${BASH_LINENO[0]}: $BASH_COMMAND" >&2
  report_disk_if_full
}
trap on_error ERR

abort ()
{
  echo >&2 && echo "Fehler in Skript \"$0\": $*" >&2
  exit 1
}

replace_string_in_files ()
{
  local DIR="$1"
  local STRING_TO_REPLACE="$2"
  local REPLACEMENT_STRING="$3"

  find "$DIR" -type f -print0 | xargs -0 sed -i "s;$STRING_TO_REPLACE;$REPLACEMENT_STRING;g"
}

read_uptime_as_integer ()
{
  local PROC_UPTIME_CONTENTS
  PROC_UPTIME_CONTENTS="$(</proc/uptime)"

  local PROC_UPTIME_COMPONENTS
  IFS=$' \t' read -r -a PROC_UPTIME_COMPONENTS <<< "$PROC_UPTIME_CONTENTS"

  local UPTIME_AS_FLOATING_POINT=${PROC_UPTIME_COMPONENTS[0]}

  # Das Format von /proc/uptime ist nicht genau dokumentiert, ich bin mir also
  # nicht sicher, ob es immer einen Nachkommateil gibt. Deshalb wird der
  # ganzzahlige Teil eines Werts wie "123" oder "123.45" herausgegriffen.
  # Hoffentlich liefert /proc/uptime nie einen Wert wie ".12" oder "12.", denn
  # damit kommt der folgende Code nicht zurecht.

  local REGEXP="^([0-9]+)(\\.[0-9]+)?\$"

  if ! [[ $UPTIME_AS_FLOATING_POINT =~ $REGEXP ]]; then
    abort "Fehler beim Auswerten dieses Uptime-Werts: $UPTIME_AS_FLOATING_POINT"
  fi

  UPTIME=${BASH_REMATCH[1]}
}

get_human_friendly_elapsed_time ()
{
  local -i SECONDS="$1"

  if (( SECONDS <= 59 )); then
    ELAPSED_TIME_STR="$SECONDS Sekunden"
    return
  fi

  local -i V="$SECONDS"

  ELAPSED_TIME_STR="$(( V % 60 )) Sekunden"

  V="$(( V / 60 ))"

  ELAPSED_TIME_STR="$(( V % 60 )) Minuten, $ELAPSED_TIME_STR"

  V="$(( V / 60 ))"

  if (( V > 0 )); then
    ELAPSED_TIME_STR="$V Stunden, $ELAPSED_TIME_STR"
  fi

  printf -v ELAPSED_TIME_STR  "%s (%'d Sekunden)"  "$ELAPSED_TIME_STR"  "$SECONDS"
}


# Stellt jeder Zeile einen Zeitstempel voran, sofern ein awk mit strftime da
# ist. mawk und busybox awk koennen das nicht, deshalb die Pruefung beim Start.
# Ohne passendes awk laeuft die Ausgabe unveraendert durch, statt zu scheitern.
timestamp_lines ()
{
  if [ "$TIMESTAMP_AWK" = "" ]; then
    cat
  else
    "$TIMESTAMP_AWK" '{ print strftime("[%H:%M:%S]"), $0; fflush() }'
  fi
}


# Raeumt den PATH auf, bevor irgendetwas gebaut wird.
#
# Unter WSL reicht Windows seinen eigenen PATH durch. Ein Eintrag wie
# "/mnt/c/Program Files/PuTTY/" ist fuer sich genommen gueltig, zerfaellt im
# Build-System aber am Leerzeichen zu "/mnt/c/Program" und "Files/PuTTY/" -
# und ein *relativer* Eintrag im PATH bringt "find -execdir" dazu, die Arbeit
# grundsaetzlich zu verweigern:
#
#   find: The relative path 'Files/PuTTY/' is included in the PATH environment
#         variable, which is insecure in combination with the -execdir action
#
# OpenWrt benutzt genau das in package/install, um die Zeitstempel des
# root-Verzeichnisses zu normalisieren. Der Lauf stirbt damit erst nach der
# halben Bauzeit eines Targets, mit einer Meldung, die nach allem aussieht,
# nur nicht nach dem PATH. Deshalb hier, am Anfang, statt dort.
#
# Entfernt werden: relative Eintraege, leere Eintraege (die "." bedeuten) und
# Eintraege mit Leerzeichen. Nichts davon gehoert in einen Build-PATH.
sanitize_path ()
{
  local ENTRY
  local -a KEPT=()
  local -a DROPPED=()
  local SAVED_IFS="$IFS"

  IFS=':'
  for ENTRY in $PATH; do
    if [ -z "$ENTRY" ] || [[ $ENTRY != /* ]] || [[ $ENTRY == *" "* ]]; then
      DROPPED+=( "${ENTRY:-<leer>}" )
    else
      KEPT+=( "$ENTRY" )
    fi
  done
  IFS="$SAVED_IFS"

  if (( ${#DROPPED[@]} == 0 )); then
    return
  fi

  if (( ${#KEPT[@]} == 0 )); then
    abort "Nach dem Aufraeumen waere der PATH leer. Eintraege: $PATH"
  fi

  local OLD_PATH="$PATH"
  printf -v PATH "%s:" "${KEPT[@]}"
  PATH="${PATH%:}"
  export PATH

  echo "Fuer diesen Build ${#DROPPED[@]} unbrauchbare(n) PATH-Eintrag/-Eintraege entfernt:"
  for ENTRY in "${DROPPED[@]}"; do
    echo "  $ENTRY"
  done
  echo "  (relativ, leer oder mit Leerzeichen - \"find -execdir\" verweigert damit die Arbeit)"
  unset OLD_PATH
}

detect_timestamp_awk ()
{
  local CANDIDATE

  TIMESTAMP_AWK=""

  if [ "$BUILD_LOG_TIMESTAMPS" != true ]; then
    return
  fi

  for CANDIDATE in gawk awk; do
    if command -v "$CANDIDATE" >/dev/null 2>&1 &&
       "$CANDIDATE" 'BEGIN { if (strftime("%s") == "") exit 1 }' >/dev/null 2>&1; then
      TIMESTAMP_AWK="$CANDIDATE"
      return
    fi
  done

  echo "Hinweis: kein awk mit strftime gefunden, die Build-Logs bekommen keine Zeitstempel."
}


# Liefert "<commit>  (<branch>, sauber|N Aenderungen)" fuer ein Git-Verzeichnis.
git_state ()
{
  local DIR="$1"

  if [ ! -d "$DIR/.git" ]; then
    echo "kein Git-Verzeichnis"
    return
  fi

  local COMMIT BRANCH DIRTY_COUNT STATE

  COMMIT="$(git -C "$DIR" rev-parse HEAD 2>/dev/null || echo "?")"
  BRANCH="$(git -C "$DIR" rev-parse --abbrev-ref HEAD 2>/dev/null || echo "?")"
  DIRTY_COUNT="$(git -C "$DIR" status --porcelain 2>/dev/null | wc -l)"

  if [ "$DIRTY_COUNT" -eq 0 ]; then
    STATE="sauber"
  else
    STATE="$DIRTY_COUNT Aenderungen"
  fi

  echo "$COMMIT  ($BRANCH, $STATE)"
}


# Herkunft: Stand von Firmware-Repo, Buildsystem und Gluon, die Pins der
# Module und Patch-Repos. Fuer build-info.txt (MODE voll, nach dem Bau) und
# fuer herkunft.txt des laufenden Laufs (soll vor prepare, voll danach).
print_origin ()
{
  local TEMPLATE_NAME="$1"
  local SITE_CODE="$2"
  local MODE="${3:-voll}"
  local MODULE PINNED ACTUAL

  echo "Firmware-Repo:  $(git_state "$SANDBOX_DIR")"
  echo "Buildsystem:    $(git_state "$BUILDSYS_DIR")"
  if [ "$MODE" = voll ]; then
    echo "Gluon:          $(git_state "$GLUON_DIR")"
  fi
  if [ -n "$GLUON_COMMIT" ]; then
    echo "Gluon-Pin:      $GLUON_COMMIT (GLUON_COMMIT in der Konfiguration)"
  else
    echo "Gluon-Pin:      keiner, Kopf von origin/${ALL_SITE_GLUON_BRANCHES[0]-?}"
  fi
  if [ -n "${APK_PUBKEY_FILE:-}" ]; then
    echo "apk-Schluessel: buildkeys/$APK_PUBKEY_FILE (sha256 $(sha256sum <"$SANDBOX_DIR/buildkeys/$APK_PUBKEY_FILE" | cut -c1-16))"
  fi
  echo
  if [ "$MODE" = soll ]; then
    # Vor prepare stehen die Module noch auf dem alten Stand, ein Vergleich
    # meldete jede neue Pin als Abweichung. Deshalb nur die Pins der Site.
    echo "Feed-Pins der Site (modules), Soll; Soll gegen Ist folgt nach prepare:"
    sed -n 's/^\([A-Z0-9_]*_COMMIT\)=\(.*\)$/\1 \2/p' \
        "$SANDBOX_DIR/assembled/$TEMPLATE_NAME/$SITE_CODE/modules" 2>/dev/null \
      | while read -r VAR PINNED; do
          printf "  %-30s %s\n" "$VAR" "$PINNED"
        done
  else
    # Verglichen wird gegen den Zweig "base", nicht gegen HEAD: "make update"
    # legt ueber base den Zweig "patched" mit Gluons eigenen Patches, HEAD
    # weicht dort also planmaessig ab. Genauso prueft Gluons module_check.sh.
    echo "Module, Soll (modules) gegen Ist (Zweig base):"

    # In einer Subshell, die modules.sh eingelesen hat: dort stehen die
    # Soll-Commits als <MODUL>_COMMIT bereit, so wie Gluons eigenes
    # scripts/module_check.sh sie liest.
    (
      cd "$GLUON_DIR" || exit 0
      export GLUON_SITEDIR="$SANDBOX_DIR/assembled/$TEMPLATE_NAME/$SITE_CODE"
      . scripts/modules.sh 2>/dev/null || exit 0

      for MODULE in $GLUON_MODULES; do
        VAR="$(echo "$MODULE" | tr '[:lower:]/' '[:upper:]_')_COMMIT"
        eval "PINNED=\${$VAR:-}"
        ACTUAL="$(git -C "$GLUON_DIR/$MODULE" rev-parse heads/base 2>/dev/null || echo "-")"
        PATCHED="$(git -C "$GLUON_DIR/$MODULE" rev-parse HEAD 2>/dev/null || echo "-")"

        if [ "$PINNED" = "$ACTUAL" ]; then
          if [ "$PATCHED" = "$ACTUAL" ]; then
            printf "  %-22s %s\n" "$MODULE" "$PINNED"
          else
            printf "  %-22s %s  (gepatcht: %s)\n" "$MODULE" "$PINNED" "${PATCHED:0:12}"
          fi
        else
          printf "  %-22s Soll %s\n  %-22s Ist  %s   ABWEICHUNG\n" \
                 "$MODULE" "${PINNED:-?}" "" "$ACTUAL"
        fi
      done
    )
  fi

  # Patch-Repos, sofern die Site eine Pin-Datei patchrepos hat (siehe
  # templates/common/prepare.sh): Soll-Commit aus der Datei gegen den Stand,
  # den prepare.sh unter patch-repos/<name> ausgecheckt hat.
  local PIN_FILE="$SANDBOX_DIR/assembled/$TEMPLATE_NAME/$SITE_CODE/patchrepos"
  if [ -f "$PIN_FILE" ]; then
    echo
    if [ "$MODE" = soll ]; then
      echo "Patch-Repos, Soll (patchrepos):"
    else
      echo "Patch-Repos, Soll (patchrepos) gegen Ist (patch-repos/<name>):"
    fi
    (
      PATCHREPOS=""
      . "$PIN_FILE" 2>/dev/null || exit 0
      if [ -n "${PATCHREPOS_LOCAL_FILE:-}" ]; then
        . "$PATCHREPOS_LOCAL_FILE" 2>/dev/null || exit 0
      fi
      for NAME in $PATCHREPOS; do
        PREFIX="PATCHREPO_$(printf '%s' "$NAME" | tr 'a-z-' 'A-Z_')"
        eval "PINNED=\${${PREFIX}_COMMIT:-}"
        eval "REPO=\${${PREFIX}_REPO:-}"
        DIR="$SANDBOX_DIR/patch-repos/$NAME"
        ACTUAL="$(git -C "$DIR" rev-parse HEAD 2>/dev/null || echo "-")"
        if [ "$MODE" = soll ]; then
          printf "  %-22s %s\n" "$NAME" "${PINNED:-?}"
        elif [ "$PINNED" = "$ACTUAL" ]; then
          if [ -z "$(git -C "$DIR" status --porcelain 2>/dev/null)" ]; then
            printf "  %-22s %s\n" "$NAME" "$PINNED"
          else
            printf "  %-22s %s  (lokale Aenderungen)\n" "$NAME" "$PINNED"
          fi
        else
          printf "  %-22s Soll %s\n  %-22s Ist  %s   ABWEICHUNG\n" \
                 "$NAME" "${PINNED:-?}" "" "$ACTUAL"
        fi
        printf "  %-22s %s\n" "" "${REPO:-?}"
      done
    )
  fi
}

# Herkunft des laufenden Laufs, live unter images/running/buildinfo/herkunft.txt
# und damit auf dem Spiegel des images-Verzeichnisses lesbar. build-info.txt
# entsteht erst, wenn eine Domain fertig ist - viel zu spaet, um einem Lauf
# anzusehen, ob er den richtigen Stand baut (26112714sta lief ueber eine
# Stunde mit dem alten Feed-Pin, weil der Pull nicht durchgekommen war).
# Zweimal geschrieben: "soll" gleich nach dem Zusammenbau der Sites (die Pins
# laut Konfiguration), "voll" nach prepare (Soll gegen Ist wie in
# build-info.txt). Module und Patch-Repos stehen dort fuer die erste Domain;
# sie kommen aus templates/common und sind fuer alle gleich.
# Darf den Lauf nie aufhalten: Aufruf immer mit "|| true".
write_run_origin ()
{
  local MODE="$1"
  local DIR="$SANDBOX_DIR/images/running/buildinfo"
  local OUT="$DIR/herkunft.txt"

  mkdir -p -- "$DIR"
  {
    echo "Herkunft des Laufs $SBRANCH"
    echo "=============================="
    echo
    if [ "$MODE" = soll ]; then
      echo "Stand:          vor prepare, $(date "+%F %T") (Pins laut Konfiguration; Soll gegen Ist folgt nach prepare)"
    else
      echo "Stand:          nach prepare, $(date "+%F %T")"
    fi
    echo "Lauf seit:      $(date -d "@$BUILD_START_EPOCH" "+%F %T")"
    echo "Ausgabe:        images-$DATE_SUFFIX"
    echo "Host:           $(uname -n) ($(uname -sr))"
    echo "Aufruf:         $BUILD_COMMAND_LINE"
    echo
    print_origin "${ALL_SITE_TEMPLATE_NAMES[0]}" "${ALL_SITE_CODES[0]}" "$MODE"
    echo
    echo "Targets:        ${BUILD_TARGETS[*]}"
    echo "Domains:        ${ALL_SITE_CODES[*]}"
  } > "$OUT.tmp" 2>/dev/null
  mv -f -- "$OUT.tmp" "$OUT"
  echo "Herkunft des Laufs ($MODE): $OUT"
}

# Schreibt die Herkunftsdaten neben die Images. Ohne diese Datei laesst sich
# hinterher nicht feststellen, aus welchem Stand ein Image entstanden ist -
# die Konfigurationsdateien daneben zeigen nur den Inhalt, nicht die Version.
write_build_info ()
{
  local SITE_IMAGE_DIR="$1"
  local RELBRANCH="$2"
  local TEMPLATE_NAME="$3"
  local SITE_CODE="$4"

  local INFO="$SITE_IMAGE_DIR/build-info.txt"
  local MODULE MODULE_LIST PINNED ACTUAL

  # Nur die Zeit dieser Domain, nicht die des ganzen Laufs. Bis 2026-09-10 stand
  # hier BUILD_START_EPOCH, also der Beginn des Skriptlaufs - dadurch trugen alle
  # Domains eines Laufs dieselbe Startzeit, und die ausgewiesene Dauer wuchs mit
  # jeder weiteren Domain an, statt die eigene zu nennen.
  #
  # Summiert aus SITE_SECONDS_FILE. Die Datei liegt in images/running und
  # ueberlebt damit einen Abbruch: beim --resume stehen die Zeiten der schon
  # erledigten Schritte noch darin, die Summe ist also auch dann vollstaendig.
  local -i SITE_SECONDS
  SITE_SECONDS="$(awk -F'\t' -v k="$TEMPLATE_NAME/$SITE_CODE" \
                   '$1 == k { s += $2 } END { print s + 0 }' \
                   "$SITE_SECONDS_FILE" 2>/dev/null || echo 0)"
  local SITE_ELAPSED_STR
  get_human_friendly_elapsed_time "$SITE_SECONDS"
  SITE_ELAPSED_STR="$ELAPSED_TIME_STR"

  {
    echo "Herkunft dieses Images"
    echo "======================"
    echo
    echo "Release:        $SBRANCH"
    echo "Domain:         $SITE_CODE (Template $TEMPLATE_NAME, Zweig $RELBRANCH)"
    echo "Bauzeit:        $SITE_ELAPSED_STR"
    echo "Lauf:           $(date -d "@$BUILD_START_EPOCH" "+%F %T") bis $(date "+%F %T") ($(( ( $(date +%s) - BUILD_START_EPOCH ) / 60 )) Minuten)"
    echo "Host:           $(uname -n) ($(uname -sr))"
    echo "Aufruf:         $BUILD_COMMAND_LINE"
    echo
    print_origin "$TEMPLATE_NAME" "$SITE_CODE" voll
    echo
    echo "Targets:        ${TARGETS[*]}"
    echo "Domains:        ${ALL_SITE_CODES[*]}"

    # Je Target dieses Laufs eine Datei, geschrieben von
    # report_kernel_versions gleich nach dem Bau.
    local T KERNEL_LINES KERNEL_FILE
    local -a KERNEL_FILES=()
    for T in "${TARGETS[@]}"; do
      KERNEL_FILE="$SANDBOX_DIR/images/running/buildinfo/kernel-$TEMPLATE_NAME-$SITE_CODE-$T.txt"
      if [ -f "$KERNEL_FILE" ]; then
        KERNEL_FILES+=( "$KERNEL_FILE" )
      fi
    done
    KERNEL_LINES=""
    if (( ${#KERNEL_FILES[@]} > 0 )); then
      KERNEL_LINES="$(sort -u -- "${KERNEL_FILES[@]}")"
    fi
    if [ -n "$KERNEL_LINES" ]; then
      echo
      echo "Kernel und WLAN-Treiber laut OpenWrt-Manifest:"
      printf "%s\n" "$KERNEL_LINES" | sed 's/^/  /'
    fi

    # Die Patchliste aus dem Protokoll des Vorbereitungslaufs. Sie steht dort
    # ohnehin, aber verstreut ueber Zehntausende Zeilen Buildausgabe.
    if [ -f "$SANDBOX_DIR/assembled/prepare.log" ]; then
      echo
      awk '
    {
      line = $0
      sub(/^\[[0-9:]+\] +/, "", line)

      if (line ~ /Phase pre-update/)  { phase = "pre-update";  next }
      if (line ~ /Phase post-update/) { phase = "post-update"; next }

      if (line ~ /--- Patching module /) {
        n = split(line, part, /\047/)
        if (n >= 2) {
          mod = part[2]
          if (!(mod in seenmod)) { modorder[++nmod] = mod; seenmod[mod] = 1 }
        }
        next
      }

      if (line ~ /^Applying: /) {
        subj = line; sub(/^Applying: /, "", subj)
        gluonpatch[mod] = gluonpatch[mod] sprintf("      %s\n", subj)
        gluoncount[mod]++
        next
      }

      # "kopiert" und "liegt bereits im Baum" kommen von copy_into_tree:
      # Patches, die wir nur ablegen und die OpenWrt selbst anwendet.
      # Ohne sie fehlten hier der Zbit- und der MIPS-TLB-Patch.
      if (line ~ /\.patch: (angewendet|bereits angewendet|kopiert|liegt bereits im Baum|\047)/) {
        name = line
        sub(/^ +/, "", name)
        sub(/.*\//, "", name)
        res = name
        sub(/^[^:]+: +/, "", res)
        sub(/\.$/, "", res)
        sub(/:.*/, "", name)
        if (res ~ /^\047/) res = "schon im Baum"
        ours[++nours] = sprintf("      %-40s %s\n", name, res)
        ourphase[nours] = (phase == "" ? "?" : phase)
        next
      }
    }
    END {
      print "Patches"
      print "-------"
      print ""
      print "  Von Gluon auf die Module angewendet (make update):"
      for (i = 1; i <= nmod; i++) {
        m = modorder[i]
        if (gluoncount[m] > 0) {
          printf "    %s (%d):\n", m, gluoncount[m]
          printf "%s", gluonpatch[m]
        }
      }
      print ""
      print "  Von uns angewendet (prepare.sh):"
      for (p = 1; p <= 2; p++) {
        ph = (p == 1 ? "pre-update" : "post-update")
        first = 1
        for (i = 1; i <= nours; i++) {
          if (ourphase[i] == ph) {
            if (first) { printf "    %s:\n", ph; first = 0 }
            printf "%s", ours[i]
          }
        }
      }
    }
' "$SANDBOX_DIR/assembled/prepare.log"
    fi
  } > "$INFO"

  echo "Herkunft geschrieben nach \"$INFO\"."
}

# Mit Target: das Log genau eines Bauschritts, build-<target>.log. Ohne: das
# Log des Abschlusses der Domain, build.log, in das finalize schreibt.
#
# Beide liegen nur, solange ihr Schritt laeuft, ungepackt in assembled/. Ist ein
# Schritt durch, wandert sein Log gepackt nach images/running (store_target_log,
# finish_site_log) - assembled/ raeumt jeder Lauf ab, auch der --resume.
#
# Warum je Target getrennt: im Parallelbetrieb bauen mehrere Worker
# verschiedene Targets derselben Domain gleichzeitig. In ein gemeinsames Log
# geschrieben, ergaebe das zwar keine zerrissenen Zeilen (tee --append, kurze
# Zeilen sind atomar), aber ein Durcheinander aus zwei Builds Zeile um Zeile.
# finish_site_log fuegt die Teile beim Abschluss in Target-Reihenfolge zusammen,
# das veroeffentlichte build.log.gz sieht also aus wie immer.
get_site_log_filename ()
{
  local TEMPLATE_NAME="$1"
  local SITE_CODE="$2"
  local TARGET="${3:-}"

  if [ -n "$TARGET" ]; then
    LOG_FILENAME="$SANDBOX_DIR/assembled/$TEMPLATE_NAME/$SITE_CODE/build-$TARGET.log"
  else
    LOG_FILENAME="$SANDBOX_DIR/assembled/$TEMPLATE_NAME/$SITE_CODE/build.log"
  fi
}

# Wohin die Logs einer Domain gepackt wandern: in ihr Site-Verzeichnis unter
# images/running. Das ueberlebt einen Abbruch und den --resume, und waehrend des
# Laufs sind die Logs fertiger Targets dort schon zu sehen.
get_site_log_dir ()
{
  SITE_LOG_DIR="$SANDBOX_DIR/images/running/$1/$2/site"
}

# Packt das Log eines durchgelaufenen Bauschritts sofort weg, als
# site/build-<target>.log.gz. Aufgerufen nur nach erfolgreichem make und vor
# state_mark: ein als gebaut vermerktes Target hat damit immer sein Log.
#
# Frueher lag es bis zum Laufende ungepackt in assembled/ und war bei einem
# --resume weg, weil generate_all_site_configs assembled/ mit rm -rf raeumt.
#
# Ueber .tmp und mv: ein Abbruch mitten im Packen hinterlaesst kein halbes
# .gz, das spaeter als vollstaendig durchginge. Wird das Target nach einem
# Abbruch zwischen mv und state_mark neu gebaut, ersetzt das neue Log das alte.
store_target_log ()
{
  local TEMPLATE_NAME="$1"
  local SITE_CODE="$2"
  local TARGET="$3"
  local SITE_LOG_DIR
  get_site_log_dir "$TEMPLATE_NAME" "$SITE_CODE"
  local ROH="$SANDBOX_DIR/assembled/$TEMPLATE_NAME/$SITE_CODE/build-$TARGET.log"
  local GZ="$SITE_LOG_DIR/build-$TARGET.log.gz"

  [ -f "$ROH" ] || return 0
  mkdir --parents -- "$SITE_LOG_DIR"
  gzip --best --stdout -- "$ROH" > "$GZ.tmp"
  mv -- "$GZ.tmp" "$GZ"
  rm -f -- "$ROH"
}

# Setzt beim Abschluss einer Domain site/build.log.gz zusammen: die gepackten
# Logs der Targets in der Reihenfolge der Targetliste - so, wie es unter
# BUILD_ORDER=domain schon immer aussah - und dahinter das Log von finalize.
# Aufgerufen, wenn finalize_site durch ist, also vollstaendig.
#
# Einmal entpackt und als Ganzes neu gepackt statt die .gz einfach
# aneinanderzuhaengen. Das Aneinanderhaengen waere gueltiges gzip, und zcat,
# zgrep und zless kaemen damit zurecht, aber nicht jedes Werkzeug liest ueber
# das erste Member hinaus. Die paar Sekunden sind es wert.
#
# Wiederholbar: die Teile bleiben liegen, bis state_mark finalize geschrieben
# ist (drop_target_log_parts). Bricht der Lauf dazwischen ab, entsteht
# build.log.gz beim naechsten finalize einfach neu aus denselben Teilen. Gibt
# es keine Teile, aber schon ein build.log.gz, bleibt dessen Inhalt vorn stehen.
finish_site_log ()
{
  local TEMPLATE_NAME="$1"
  local SITE_CODE="$2"
  local SITE_LOG_DIR
  get_site_log_dir "$TEMPLATE_NAME" "$SITE_CODE"
  local GZ="$SITE_LOG_DIR/build.log.gz"
  local FIN="$SANDBOX_DIR/assembled/$TEMPLATE_NAME/$SITE_CODE/build.log"
  local TARGET
  local -a TEILE=()

  for TARGET in "${BUILD_TARGETS[@]}"; do
    [ -f "$SITE_LOG_DIR/build-$TARGET.log.gz" ] && TEILE+=( "$SITE_LOG_DIR/build-$TARGET.log.gz" )
  done
  if (( ${#TEILE[@]} == 0 )) && [ -f "$GZ" ]; then
    TEILE=( "$GZ" )
  fi

  mkdir --parents -- "$SITE_LOG_DIR"
  {
    (( ${#TEILE[@]} == 0 )) || gzip --decompress --stdout -- "${TEILE[@]}"
    [ ! -f "$FIN" ] || cat -- "$FIN"
  } | gzip --best > "$GZ.tmp"
  mv -- "$GZ.tmp" "$GZ"
}

# Raeumt nach dem Abschluss einer Domain die Einzelteile weg: die gepackten
# Target-Logs, jetzt in build.log.gz enthalten, und das ungepackte Log von
# finalize in assembled/. Erst nach state_mark finalize, siehe finish_site_log;
# und noch einmal, wenn eine abgeschlossene Domain uebersprungen wird, falls ein
# Abbruch genau zwischen state_mark und hier lag.
drop_target_log_parts ()
{
  local TEMPLATE_NAME="$1"
  local SITE_CODE="$2"
  local SITE_LOG_DIR
  get_site_log_dir "$TEMPLATE_NAME" "$SITE_CODE"
  local TARGET

  for TARGET in "${BUILD_TARGETS[@]}"; do
    rm -f -- "$SITE_LOG_DIR/build-$TARGET.log.gz"
  done
  rm -f -- "$SANDBOX_DIR/assembled/$TEMPLATE_NAME/$SITE_CODE/build.log"
}
# Vorgabewerte fuer jede Einstellung, die build.conf ueberschreiben darf. Sie
# greifen fuer alles, was build.conf nicht setzt.
set_config_defaults ()
{
  SBRANCH_MODE="date"
  SBRANCH_FIXED=""

  # Pruefung des Release-Namens gegen veroeffentlichte Manifeste, siehe
  # release_name_check. Leer: nur gegen die fertigen Laeufe unter images/.
  RELEASE_CHECK_URL=""
  RELEASE_CHECK_BRANCHES="stable broken experimental"

  MAKECLEAN=false
  GITRESET=false

  MAKE_J_VAL=0
  MAKE_J_FACTOR=2

  BROKEN=1
  AUTOUPDATER_ENABLED=true
  VERBOSE_BUILD=true
  BUILD_LOG=false
  BUILD_LOG_TIMESTAMPS=true
  GLUON_SITE_VERSION="$(date +%Y%m%d)"
  GLUONDEVICES=""
  # Leer: Gluon auf den Kopf des Zweigs aus Spalte 2 der sites-Datei. Gesetzt:
  # genau dieser Commit (muss auf dem Zweig liegen), siehe gluon_target_ref.
  GLUON_COMMIT=""
  SIGNKEY_FILE="untrustworthy-buildbot-signkey.priv"
  # Paketfeeds ab OpenWrt 25.12 (apk): fester Schluessel statt eines von
  # OpenWrt erzeugten, siehe apk_key_install. Oeffentlicher Teil unter
  # buildkeys/, privater als absoluter Pfad ausserhalb jedes Checkouts.
  APK_PUBKEY_FILE=""
  APK_SIGNKEY_FILE=""

  BUILD_ORDER="domain"
  BUILD_TIMES_FILE="$SANDBOX_DIR/build-times.csv"

  # Parallelbetrieb, siehe build.conf. 1 = seriell wie bisher, ohne Overlay.
  WORKERS=1
  WORKER_START_DELAY=60
  WORKERS_AUTO_START=3
  METRICS=true
  # Parallelbetrieb: true = golden tree mit der ersten Domain seriell
  # durchbauen, dann die uebrigen Domains in Overlays. false = Baum je Target:
  # golden tree nur vorbereiten (prepare), jeder Worker baut sein Target ueber
  # alle Domains von Anfang an, siehe build_parallel.
  GOLDEN_COMPILE=true

  # Platzschaetzung vor dem Lauf, siehe space_check und build.conf.
  SPACE_CHECK=true
  SPACE_UNIT_MB=250
  SPACE_TARGET_MB=50
  SPACE_WORKER_BASE_MB=3000
  SPACE_WORKER_DOMAIN_MB=200
  # Mit GOLDEN_COMPILE=false statt SPACE_WORKER_BASE_MB: das upperdir haelt
  # dann den ganzen Targetbau, nicht nur das Delta zum golden tree.
  SPACE_WORKER_FULL_MB=15000
  SPACE_RESERVE_MB=20480
  DISK_FULL_MB=1024

  # Quellen vorab holen, mit Wiederholung. 0 Versuche schaltet den Schritt ab.
  # Die Wiederholungen gelten auch fuer jeden anderen Schritt mit Netzfehler,
  # siehe net_retry.
  DOWNLOAD_ATTEMPTS=5
  DOWNLOAD_RETRY_DELAY=30

  # Schlafmodus bei Netzausfall, siehe net_retry: alle NET_WAIT_INTERVAL
  # Sekunden pruefen, nach NET_WAIT_MAX aufgeben. 0 schaltet ihn ab.
  NET_WAIT_INTERVAL=600
  NET_WAIT_MAX=7200
  NET_CHECK_HOST="github.com"

  DATE_SUFFIX_FORMAT="+%s"
  SITE_COPY_EXCLUDES=( '*.old' '*.backup' '*~' '*.nonworking' )

  # Overlay-Pruefung nach jedem Bauschritt, siehe check_overlay_headroom:
  # Warnung, wenn das beschreibbare jffs2-Overlay eines NOR-Geraets unter
  # diesem Wert liegt (KB). 0 schaltet die Pruefung ab.
  OVERLAY_WARN_KB=448
}

# Fingerabdruck des golden tree: alles, was bestimmt, WAS im Baum kompiliert
# steht - unabhaengig davon, welche Domains daraus gebaut werden.
#
# Er wird aus den EINGABEN gebildet, vor prepare, und nicht aus dem fertigen
# Baum. Der naheliegende andere Weg - immer git reset und die Patches
# anwenden, dann ueber den Baum hashen - taugt nicht: beides setzt die
# Aenderungszeiten aller gepatchten Dateien neu, auch bei identischem Inhalt,
# und OpenWrt entscheidet teils an Aenderungszeiten ueber Neubauten. Ein
# golden tree, der bei jedem Lauf angefasst wird, ist keiner mehr. Passt der
# Fingerabdruck, bleibt der Baum deshalb komplett unberuehrt.
#
# Das ist nur sicher, wenn er JEDE Eingabe erfasst. Im Zweifel lieber zu grob:
# ein ueberfluessiger Neubau kostet so viel wie heute jeder Lauf, eine
# vergessene Eingabe dagegen erzeugt stillschweigend Images aus altem
# Quellstand.
#
#   origin/<gluonbranch>   Gluons eigene modules-Datei, also OpenWrt,
#                          packages, routing und gluon samt ihren Pins
#   templates/             alle Vorlagen samt common/ und multidomain/: die
#                          Site-modules (Feed-Pins neanderfunk, ffac,
#                          community), image-customization.lua, site.mk
#                          (etwa GLUON_MULTIDOMAIN), prepare.sh. Bewusst zu
#                          grob: site.conf, domains/ und i18n gehen nur in
#                          gluon-site ein, das ohnehin je Domain entsteht,
#                          loesen hier aber trotzdem einen Neubau aus.
#                          Symlinks zaehlen nicht (find -type f), die Datei,
#                          auf die sie zeigen, liegt ohnehin unter templates/.
#   patches/               alle Patch-Inhalte
#   Targets, Geraete,      welche Geraete und Pakete ueberhaupt gebaut werden
#   BROKEN
#   Host-Compiler, glibc   die Host-Werkzeuge im Baum sind dagegen gelinkt;
#                          nach einem Upgrade liefen sie auf einem Stand
#                          weiter, den niemand bewusst gewaehlt hat
#
# Nicht erfasst: sites-Datei und Domainauswahl (nur gluon-site), build.sh
# selbst, und die Laufwerte SBRANCH, DATE_SUFFIX, GLUON_SITE_VERSION, WORKERS.
#
# Der Stand, auf den der Gluon-Baum gesetzt wird: GLUON_COMMIT, falls in der
# Konfiguration gepinnt, sonst der Kopf des Zweigs. Ohne Pin baut derselbe
# Aufruf spaeter einen anderen Gluon-Stand, sobald der Zweig weiterlaeuft; mit
# Pin laesst sich ein Release genau wieder herstellen.
gluon_target_ref ()
{
  local GLUONBRANCH="$1"
  if [ -n "$GLUON_COMMIT" ]; then
    printf '%s' "$GLUON_COMMIT"
  else
    printf 'origin/%s' "$GLUONBRANCH"
  fi
}

# Nach dem fetch: Gibt es den gepinnten Commit, und liegt er auf dem Zweig?
# Ein Pin von einem anderen Zweig (etwa 2023.2 in einem 2025.1-Lauf) ist
# fast sicher ein Versehen.
check_gluon_pin ()
{
  local GLUONBRANCH="$1"
  [ -n "$GLUON_COMMIT" ] || return 0
  git -C "$GLUON_DIR" cat-file -e "$GLUON_COMMIT^{commit}" 2>/dev/null \
    || abort "GLUON_COMMIT $GLUON_COMMIT gibt es im Gluon-Baum nicht (nach git fetch)."
  git -C "$GLUON_DIR" merge-base --is-ancestor "$GLUON_COMMIT" "origin/$GLUONBRANCH" \
    || abort "GLUON_COMMIT $GLUON_COMMIT liegt nicht auf dem Branch $GLUONBRANCH (Spalte 2 der sites-Datei)."
  # Auf den Pin setzt nur "git reset --hard" (GITRESET=true, beim Aufbau des
  # golden tree immer). Seriell mit GITRESET=false baut der Baum, wie er ist.
  if [ "$GITRESET" = true ] || (( WORKERS > 1 )); then
    echo "Gluon gepinnt auf $GLUON_COMMIT (Branch $GLUONBRANCH)."
  elif [ "$(git -C "$GLUON_DIR" rev-parse HEAD)" = "$(git -C "$GLUON_DIR" rev-parse "$GLUON_COMMIT^{commit}")" ]; then
    echo "Gluon steht auf dem Pin $GLUON_COMMIT (Branch $GLUONBRANCH), GITRESET=false."
  else
    echo "WARNUNG: GLUON_COMMIT $GLUON_COMMIT wirkt nicht: GITRESET=false, gebaut wird der vorhandene Stand $(git -C "$GLUON_DIR" rev-parse --short HEAD)." >&2
  fi
}

# Editor-Reste (SITE_COPY_EXCLUDES, etwa modules~) bleiben aussen vor, sonst
# baute ein gespeicherter Editorpuffer den golden tree neu.
golden_fingerprint ()
{
  local GLUONBRANCH="$1"
  local -a AUSSCHLUSS=()
  local MUSTER

  for MUSTER in "${SITE_COPY_EXCLUDES[@]}"; do
    AUSSCHLUSS+=( ! -name "$MUSTER" )
  done

  {
    echo "gluon=$(git -C "$GLUON_DIR" rev-parse --verify "$(gluon_target_ref "$GLUONBRANCH")^{commit}")"
    # Sortiert: die Reihenfolge in targets.conf aendert nichts daran, was
    # kompiliert wird, und soll keinen Neubau ausloesen.
    echo "targets=$(printf '%s\n' "${BUILD_TARGETS[@]}" | sort | tr '\n' ' ')"
    echo "devices=$GLUONDEVICES"
    echo "broken=$BROKEN"
    # sed statt head: head schliesst die Pipe nach der ersten Zeile, ldd
    # bekommt beim Weiterschreiben SIGPIPE, und mit pipefail plus errtrace
    # meldete der ERR-Trap dann "Abbruch mit Exitcode 141" (harmlos, die Zeile
    # war vollstaendig). sed liest alles, es gibt kein SIGPIPE.
    echo "cc=$(gcc --version 2>/dev/null | sed -n 1p)"
    echo "libc=$(ldd --version 2>/dev/null | sed -n 1p)"
    fingerprint_apk_key
    # Sortiert, damit die Reihenfolge im Dateisystem keine Rolle spielt.
    ( cd "$SANDBOX_DIR" \
        && find patches templates -type f "${AUSSCHLUSS[@]}" -print0 \
         | sort -z | xargs -0 sha256sum )
    fingerprint_patchrepos_local
  } | sha256sum | cut -d' ' -f1
}

# Raeumt ein Overlay-Arbeitsverzeichnis weg. overlayfs legt darin work/work
# mit Modus 000 an, ohne chmod scheitert das rm schon beim eigenen Benutzer.
ovl_discard_dir ()
{
  local DIR="$1"
  [ -e "$DIR" ] || return 0
  chmod -R u+rwx -- "$DIR" 2>/dev/null || true
  rm -rf -- "$DIR"
}

# Prueft, ob dieser Host kann, was ein Worker spaeter tut: rootless ein
# Kernel-overlayfs mounten, darin als eigene UID arbeiten, und dabei den
# golden tree unberuehrt lassen. Benutzt dafuer scripts/ovl-enter.sh, prueft
# also genau den Weg, den die Worker nehmen - nicht bloss, ob die Werkzeuge
# da sind. Nur ein echter Mount zeigt, ob der Kernel oder AppArmor dazwischen
# geht.
#
# Getestet wird auch "rm -rf" samt Neuanlegen am selben Ort, denn genau daran
# ist fuse-overlayfs gescheitert.
#
# 0 bei Erfolg, sonst 1 und der Grund auf stdout.
ovl_selftest ()
{
  local T="$OVL_DIR/selftest"
  local OUT

  ovl_discard_dir "$T"
  mkdir -p "$T/gold/verz/unter" "$T/w/lower" "$T/w/upper" "$T/w/work" \
    || { echo "kann $T nicht anlegen"; return 1; }
  echo golden > "$T/gold/stand"

  OUT="$(unshare -Urm "$BUILDSYS_DIR/scripts/ovl-enter.sh" \
           "$T/gold" "$T/w" "$T/gold" "$(id -u)" "$(id -g)" \
           bash -c '
             [ "$(id -u)" = "$1" ] || { echo "UID-Wechsel misslungen (uid $(id -u))"; exit 1; }
             rm -rf "$2/verz" && mkdir "$2/verz" && mkdir "$2/verz/neu" \
               || { echo "rm -rf und Neuanlegen im Overlay scheitert"; exit 1; }
             echo neu > "$2/stand"
             echo ok
           ' _ "$(id -u)" "$T/gold" 2>&1)" || true

  # Der Test hat im Overlay "stand" ueberschrieben. Steht auf dem Host danach
  # nicht mehr "golden" darin, hat das Overlay nicht isoliert.
  if [ "$(tail -n 1 <<<"$OUT")" = "ok" ] && [ "$(cat "$T/gold/stand" 2>/dev/null)" != "golden" ]; then
    OUT="das Overlay isoliert nicht - der Test hat den golden tree veraendert"
  fi

  ovl_discard_dir "$T"

  [ "$(tail -n 1 <<<"$OUT")" = "ok" ] && return 0
  echo "${OUT:-unshare lieferte nichts}" | tr '\n' ' '
  return 1
}

# Was dieser Lauf abweichend von der Konfiguration tut (seriell statt
# parallel, ohne Metriken, weniger Worker). Wird beim Rueckfall laut gemeldet
# und am Ende des Laufs noch einmal, damit es nicht in Stunden Log untergeht.
declare -a DEGRADIERT=()

# Eine Warnung, die man beim Durchscrollen nicht uebersieht. Erste Zeile ist
# die Ueberschrift, jede weitere eine Zeile darunter.
fat_warning ()
{
  local BALKEN="!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!"
  local ZEILE
  echo
  echo "$BALKEN"
  echo "!!! $1"
  shift
  for ZEILE in "$@"; do
    echo "!!!   $ZEILE"
  done
  echo "$BALKEN"
  echo
}

# Der Parallelbetrieb war gewollt (WORKERS > 1, auch aus WORKERS=auto), geht
# auf diesem Host aber nicht. Ohne --force bricht der Lauf ab, mit --force baut
# er seriell mit der konfigurierten BUILD_ORDER.
#
# Frueher lief er hier immer seriell weiter, nur mit fetter Warnung. Am
# 16.10.2026 hat das einen Volllauf mit 86 Domains still seriell gestartet:
# nach einem Reboot sperrte AppArmor die User-Namespaces wieder. Aufgefallen
# ist es nach 9 h, bei 2 von 86 Domains - seriell haette der Lauf rund zehn
# Tage gebraucht. Wer WORKERS=1 setzt, will seriell und braucht kein --force.
#
#   parallel_fallback <grund> <wie weiter> [zeile ...]
#
# <grund> kommt in die Erinnerung am Ende des Laufs, die Zeilen in den Kasten.
# <wie weiter> steht nur beim Abbruch darin: wie es nach dem Beheben weitergeht.
parallel_fallback ()
{
  local GRUND="$1" WEITER="$2"
  shift 2
  if [ "$FORCE" != true ]; then
    fat_warning "PARALLELBETRIEB NICHT MOEGLICH - ABBRUCH. Seriell statt mit $WORKERS Workern gibt es nur mit --force." \
                "$@" "" "$WEITER" \
                "Ausdruecklich seriell: --force, oder WORKERS=1 in build.local.conf." \
                "Ein serieller Volllauf dauert Tage."
    abort "Parallelbetrieb nicht moeglich ($GRUND). Seriell nur mit --force."
  fi
  fat_warning "PARALLELBETRIEB NICHT MOEGLICH - mit --force baut dieser Lauf SERIELL (WORKERS=1, BUILD_ORDER=$BUILD_ORDER_KONFIG) statt mit $WORKERS Workern." \
              "$@"
  DEGRADIERT+=( "SERIELL statt mit $WORKERS Workern (--force): $GRUND" )
  WORKERS=1
  BUILD_ORDER="$BUILD_ORDER_KONFIG"
}

# Prueft vorab alles, was der Lauf an Werkzeugen und Dateien braucht, und
# meldet ALLE Maengel auf einmal.
#
# Drei Sorten Maengel: Fehlt etwas fuer den Bau selbst (git, make, ecdsasign,
# der Schluessel ...), bricht der Lauf ab. Fehlt etwas fuer den Parallelbetrieb,
# obwohl WORKERS > 1 gewollt ist, bricht er ebenfalls ab; seriell baut er dann
# nur mit --force (parallel_fallback). Fehlt nur python3 fuer den Collector,
# laeuft er ohne Metriken weiter, mit einer fetten Warnung.
#
# Ohne das scheitert ein fehlendes Werkzeug erst dort, wo es gebraucht wird.
# Das Tueckische daran ist die Reihenfolge: die Werkzeuge des Anfangs (git,
# make, patch) fallen sofort auf, aber gerade die des Endes nicht. esign ruft
# /usr/bin/ecdsasign mit festem Pfad auf, und zwar in finalize_site - also nach
# dem letzten Target einer Domain, im Volllauf Stunden nach dem Start. gzip
# braucht erst store_target_log, nach dem ersten fertig gebauten Target.
#
# Gesammelt statt beim ersten Treffer abgebrochen: wer drei Werkzeuge
# nachinstallieren muss, soll das nicht in drei Anlaeufen erfahren.
#
# Was OpenWrt selbst fuer den Bau braucht, prueft OpenWrt in prereq-build.mk
# ohnehin, und zwar gleich beim ersten make - das wird hier nicht dupliziert.
# --- apk-Schluessel ---------------------------------------------------------
#
# Ab OpenWrt 25.12 signiert der Bau die Paketindizes (packages.adb) mit
# openwrt/private-key.pem und legt openwrt/public-key.pem als
# /etc/apk/keys/public-key.pem in jedes Image. Fehlt das Paar, erzeugt OpenWrt
# still ein neues: je frischem Baum eins, im Parallelbetrieb mit
# GOLDEN_COMPILE=false sogar je Worker, und mit dem Overlay ist es wieder weg.
#
# Mit APK_PUBKEY_FILE (buildkeys/, oeffentlich, im Konfigurationsrepo) und
# APK_SIGNKEY_FILE (absoluter Pfad auf dem Build-Host, gehoert in
# build.local.conf) nimmt der Bau stattdessen ein verwaltetes Paar. Wer den
# privaten Teil hat, kann Pakete signieren, die Knoten installieren. Er
# gehoert deshalb in einen Vault und auf dem Build-Host in eine Datei, die nur
# der Baubenutzer lesen kann, nie in ein Repo, ein Log oder nach images/.

# Gibt den ersten Mangel am konfigurierten Paar aus, sonst nichts.
apk_key_problem ()
{
  if [ -z "$APK_PUBKEY_FILE" ]; then
    [ -z "$APK_SIGNKEY_FILE" ] \
      || echo "APK_PUBKEY_FILE (gesetzt ist nur APK_SIGNKEY_FILE)"
    return 0
  fi
  local PUB="$SANDBOX_DIR/buildkeys/$APK_PUBKEY_FILE"
  if ! command -v openssl >/dev/null 2>&1; then
    echo "openssl (prueft den apk-Schluessel)"
  elif [ ! -r "$PUB" ]; then
    echo "oeffentlicher apk-Schluessel buildkeys/$APK_PUBKEY_FILE (APK_PUBKEY_FILE)"
  elif [ -z "$APK_SIGNKEY_FILE" ]; then
    echo "APK_SIGNKEY_FILE in build.local.conf: Pfad des privaten apk-Schluessels zu buildkeys/$APK_PUBKEY_FILE"
  elif [ "${APK_SIGNKEY_FILE#/}" = "$APK_SIGNKEY_FILE" ]; then
    echo "absoluter Pfad in APK_SIGNKEY_FILE"
  elif [ ! -r "$APK_SIGNKEY_FILE" ]; then
    echo "privater apk-Schluessel $APK_SIGNKEY_FILE (APK_SIGNKEY_FILE)"
  elif [ -n "$(find -L "$APK_SIGNKEY_FILE" -perm /077)" ]; then
    echo "chmod 600 $APK_SIGNKEY_FILE (der private apk-Schluessel ist fuer andere lesbar)"
  elif ! openssl pkey -in "$APK_SIGNKEY_FILE" -passin pass: -pubout 2>/dev/null | cmp -s - "$PUB"; then
    echo "passender privater apk-Schluessel: $APK_SIGNKEY_FILE gehoert nicht zu buildkeys/$APK_PUBKEY_FILE"
  fi
}

# Eine Zeile fuer die Fingerabdruecke, nur mit konfiguriertem Schluessel. Ein
# Wechsel muss den golden tree neu bauen: base-files traegt den oeffentlichen
# Teil, sonst vertraute das Image dem alten Schluessel und der Feed waere mit
# dem neuen signiert.
fingerprint_apk_key ()
{
  [ -n "${APK_PUBKEY_FILE:-}" ] || return 0
  echo "apk-schluessel=$(sha256sum <"$SANDBOX_DIR/buildkeys/$APK_PUBKEY_FILE" | cut -d' ' -f1)"
}

# Legt das Paar in den OpenWrt-Baum, vor dem ersten Bauschritt und vor dem
# Start der Worker (die sehen es durch ihr Overlay). Steht es schon dort,
# bleibt alles unberuehrt. Der oeffentliche Teil zuletzt: OpenWrts Regel
# erzeugt ihn neu, wenn der private juenger ist.
apk_key_install ()
{
  local OW="$GLUON_DIR/openwrt"
  if ! grep -q '^BUILD_KEY_APK_SEC=' "$OW/rules.mk" 2>/dev/null; then
    [ -z "$APK_PUBKEY_FILE" ] \
      || echo "apk-Schluessel: dieses OpenWrt kennt kein apk, APK_PUBKEY_FILE bleibt ohne Wirkung."
    return 0
  fi

  if [ -z "$APK_PUBKEY_FILE" ]; then
    if [ -s "$OW/private-key.pem" ] && [ -s "$OW/public-key.pem" ]; then
      return 0
    fi
    # Wenigstens ein Paar fuer alle Worker dieses Baums.
    echo "WARNUNG: kein apk-Schluessel konfiguriert (APK_PUBKEY_FILE), der Baum bekommt ein eigenes, nirgends gesichertes Paar." >&2
    command -v openssl >/dev/null 2>&1 || return 0
    rm -f -- "$OW/private-key.pem" "$OW/public-key.pem"
    ( umask 077 && openssl ecparam -name prime256v1 -genkey -noout -out "$OW/private-key.pem" ) \
      && openssl pkey -in "$OW/private-key.pem" -pubout -out "$OW/public-key.pem" \
      || abort "apk-Schluessel liess sich nicht erzeugen."
    return 0
  fi

  local PUB="$SANDBOX_DIR/buildkeys/$APK_PUBKEY_FILE"
  if ! cmp -s -- "$APK_SIGNKEY_FILE" "$OW/private-key.pem" || ! cmp -s -- "$PUB" "$OW/public-key.pem"; then
    rm -f -- "$OW/private-key.pem" "$OW/public-key.pem"
    install -m 600 -- "$APK_SIGNKEY_FILE" "$OW/private-key.pem" \
      && install -m 644 -- "$PUB" "$OW/public-key.pem" \
      || abort "apk-Schluessel liess sich nicht nach $OW kopieren."
  fi
  echo "apk-Schluessel: buildkeys/$APK_PUBKEY_FILE"
}

# Der Bau laeuft als der Benutzer, dem das Konfigurationsverzeichnis gehoert,
# nie als root. root kaeme durch die ganze Vorabpruefung und hinterliesse in
# gluon/, images/ und assembled/ Dateien, an denen der naechste Lauf des
# Baubenutzers scheitert. OpenWrt selbst bricht als root erst beim Bau der
# Host-Werkzeuge ab (configure von GNU tar), mit schon gebauten Werkzeugen gar
# nicht. Der Name des Benutzers ist nicht festgelegt, es zaehlt der Eigentuemer
# des Checkouts, wie in scripts/bau.
#
# Gibt den Mangel aus, sonst nichts.
build_user_problem ()
{
  local ZIEL="$SANDBOX_DIR" EIGNER
  [ ! -e "$SANDBOX_DIR/.git" ] || ZIEL="$SANDBOX_DIR/.git"
  EIGNER="$(stat -c %U -- "$ZIEL")"
  if [ "$EIGNER" = root ]; then
    echo "$ZIEL gehoert root. Der Bau laeuft nicht als root, der Baum muss dem Baubenutzer gehoeren."
  elif [ "$(id -u)" = 0 ]; then
    echo "build.sh laeuft nicht als root. $ZIEL gehoert $EIGNER, als $EIGNER starten."
  elif [ ! -O "$ZIEL" ]; then
    echo "$ZIEL gehoert $EIGNER, nicht $(id -un). Als $EIGNER starten."
  fi
}

# Erzeugte Vorlagen: Liegt neben den Templates eine Pruefsummendatei
# (templates/<name>.sha256, Format von sha256sum, Pfade ab dem
# Konfigurationsverzeichnis), muessen alle genannten Dateien dazu passen. Wer
# eine Vorlage aus anderen Dateien erzeugt, schreibt sie mit und nennt darin
# Eingaben und Ergebnis. Sonst baut ein Lauf still den alten Stand: Am
# 25.12.2026 stand eine Korrektur nur in der Eingabe, und das fiel erst nach
# einem vollen Lauf am fertigen Image auf.
#
# Eine Zeile je Mangel, ohne Pruefsummendatei nichts.
generated_templates_problem ()
{
  local SUMMEN ANDERS
  for SUMMEN in "$SANDBOX_DIR"/templates/*.sha256; do
    [ -f "$SUMMEN" ] || continue
    ANDERS="$(cd "$SANDBOX_DIR" && LC_ALL=C sha256sum -c --quiet --strict -- "$SUMMEN" 2>/dev/null)" && continue
    # "<datei>: FAILED" bzw. "<datei>: FAILED open or read"
    ANDERS="$(printf '%s\n' "$ANDERS" | sed -n 's/: FAILED.*$//p' | head -n 5 | paste -sd ' ')"
    echo "aktuelle Fassung von templates/$(basename "$SUMMEN" .sha256)/: geaendert seit dem Erzeugen: ${ANDERS:-(Pruefsummendatei unlesbar)}. Neu erzeugen und einchecken"
  done
}

preflight_check ()
{
  local -a FEHLT=()
  local WERKZEUG

  # Was build.sh und seine Helfer (esign, prepare.sh, lib-patch.sh) direkt
  # aufrufen.
  for WERKZEUG in git make patch sed grep awk find xargs cp rsync sort tee \
                  date stat mktemp gzip sha256sum getconf sync df tail \
                  getent timeout paste; do
    command -v "$WERKZEUG" >/dev/null 2>&1 || FEHLT+=( "$WERKZEUG" )
  done

  # Signieren. Faellt sonst erst beim Manifest der ersten Domain auf.
  if [ -n "$SIGNKEY_FILE" ]; then
    [ -x /usr/bin/ecdsasign ] \
      || FEHLT+=( "/usr/bin/ecdsasign (esign ruft es mit festem Pfad auf; Paket ecdsautils)" )
    [ -r "$SANDBOX_DIR/buildkeys/$SIGNKEY_FILE" ] \
      || FEHLT+=( "Signaturschluessel buildkeys/$SIGNKEY_FILE (SIGNKEY_FILE)" )
  fi

  # apk-Schluessel: jetzt pruefen, nicht erst nach Stunden beim Feed-Index.
  local APK_MANGEL
  APK_MANGEL="$(apk_key_problem)"
  [ -z "$APK_MANGEL" ] || FEHLT+=( "$APK_MANGEL" )

  local VORLAGE_MANGEL
  while IFS= read -r VORLAGE_MANGEL; do
    [ -z "$VORLAGE_MANGEL" ] || FEHLT+=( "$VORLAGE_MANGEL" )
  done < <(generated_templates_problem)

  # Der Collector ist ein Python-Skript. Ohne python3 ohne Metriken.
  if [ "$METRICS" = true ] && ! command -v python3 >/dev/null 2>&1; then
    METRICS=false
    DEGRADIERT+=( "ohne Metriken (METRICS=false): python3 fehlt" )
    fat_warning "python3 fehlt - dieser Lauf laeuft OHNE Collector (METRICS=false)." \
                "Keine Lastdaten, keine Empfehlung fuer WORKERS=auto. Nachruesten: python3."
  fi

  # Parallelbetrieb. Erst die Werkzeuge, dann - nur wenn die da sind - der
  # Funktionstest; ohne unshare saehe der nur dasselbe Loch noch einmal.
  local USERNS_HINWEIS=""
  local -a PAR_FEHLT=()
  if (( WORKERS > 1 )); then
    for WERKZEUG in unshare setsid flock; do
      command -v "$WERKZEUG" >/dev/null 2>&1 || PAR_FEHLT+=( "$WERKZEUG" )
    done
    # Der Scheduler erfaehrt mit "wait -n -p", welcher Worker fertig ist. Das
    # gibt es erst ab bash 5.1; aelter scheiterte er beim ersten fertigen Worker.
    if (( BASH_VERSINFO[0] < 5 || ( BASH_VERSINFO[0] == 5 && BASH_VERSINFO[1] < 1 ) )); then
      PAR_FEHLT+=( "bash ab 5.1 fuer wait -n -p, vorhanden ist $BASH_VERSION" )
    fi

    # Kein Vorab-Blick in /proc/filesystems: dort steht overlay erst, wenn das
    # Modul geladen ist, und das laedt der Kernel beim ersten Mount selbst nach
    # (auch aus einem User-Namespace, ueber den Alias fs-overlay). Auf einem
    # frisch gebooteten Ubuntu fehlte es dort, obwohl alles da war. Der
    # Selbsttest mountet wirklich und entscheidet damit allein.
    if command -v unshare >/dev/null 2>&1; then
      local GRUND
      if ! GRUND="$(ovl_selftest)"; then
        PAR_FEHLT+=( "rootless overlayfs: $GRUND" )
        # Steht overlay auch nach dem Mountversuch nicht in /proc/filesystems,
        # liess sich das Modul nicht laden.
        if ! grep -qw overlay /proc/filesystems; then
          USERNS_HINWEIS="overlayfs ist nicht geladen und liess sich nicht nachladen. Einmalig als root: modprobe overlay, dauerhaft mit einer Zeile \"overlay\" in /etc/modules-load.d/overlay.conf. Gemeint ist das Kernelmodul, nicht fuse-overlayfs - das ist fuer diesen Zweck untauglich."
        fi
        # Ubuntu ab 23.10 sperrt unprivilegierte User-Namespaces per AppArmor.
        # Steht der Schalter auf 1, ist das mit hoher Wahrscheinlichkeit die
        # Ursache - dann gleich die Abhilfe nennen statt raten zu lassen.
        local SPERRE=/proc/sys/kernel/apparmor_restrict_unprivileged_userns
        if [ -r "$SPERRE" ] && [ "$(cat "$SPERRE")" = 1 ]; then
          USERNS_HINWEIS="${USERNS_HINWEIS:+$USERNS_HINWEIS }AppArmor sperrt unprivilegierte User-Namespaces (kernel.apparmor_restrict_unprivileged_userns = 1). Einmalig als root: sysctl -w kernel.apparmor_restrict_unprivileged_userns=0, dauerhaft ueber eine Datei in /etc/sysctl.d/."
        fi
      fi
    fi
  fi

  if (( ${#FEHLT[@]} > 0 )); then
    echo >&2
    echo "Vorabpruefung: ${#FEHLT[@]} Voraussetzung(en) fuer den Bau fehlen:" >&2
    printf '  - %s\n' "${FEHLT[@]}" >&2
    abort "Bitte zuerst nachruesten. Der Lauf wuerde sonst erst dort scheitern, wo das Fehlende gebraucht wird - womoeglich Stunden nach dem Start."
  fi

  # Parallelbetrieb nicht moeglich: Abbruch, mit --force seriell weiter.
  if (( ${#PAR_FEHLT[@]} > 0 )); then
    local -a ZEILEN=( "Es fehlt:" )
    local M
    for M in "${PAR_FEHLT[@]}"; do ZEILEN+=( "  - $M" ); done
    [ -n "$USERNS_HINWEIS" ] && ZEILEN+=( "" "Abhilfe: $USERNS_HINWEIS" )
    parallel_fallback "${PAR_FEHLT[*]}" \
      "Beheben, dann neu starten; angelegt ist noch nichts." "${ZEILEN[@]}"
  fi

  echo "Vorabpruefung bestanden."
}

# Legt den Gluon-Baum an, wenn es ihn noch nicht gibt: ein voller git clone
# (kein --depth - Gluon bildet seine Version per git describe aus den Tags) des
# Branches aus Spalte 2 der Sites-Datei. Quelle GLUON_REPO, Vorgabe das
# Gluon-Repository auf GitHub. Ein vorhandener Baum bleibt unberuehrt; auf den
# richtigen Stand bringt ihn wie bisher GITRESET.
#
# Nach preflight_check, dann ist git sicher da. Frueher scheiterte ein Lauf
# ohne gluon/ erst nach der Site-Erzeugung an einem pushd.
ensure_gluon_tree ()
{
  local DIR="$SANDBOX_DIR/gluon"
  git -C "$DIR" rev-parse --git-dir >/dev/null 2>&1 && return 0

  local REPO="${GLUON_REPO:-https://github.com/freifunk-gluon/gluon.git}"
  local BRANCH
  BRANCH="$(awk '!/^[[:space:]]*#/ && NF { print $2; exit }' "$SITES_FILE")"
  [ -n "$BRANCH" ] || abort "Kein Gluon-Baum unter \"$DIR\", und in Spalte 2 von \"$SITES_FILE\" steht kein Gluon-Branch, von dem er sich klonen liesse."
  if [ -e "$DIR" ]; then
    abort "\"$DIR\" existiert, ist aber kein Git-Checkout. Entfernen; build.sh klont Gluon ($BRANCH) dann selbst."
  fi

  echo "Noch kein Gluon-Baum - klone $REPO (Branch $BRANCH) nach \"$DIR\" ..."
  local CMD
  printf -v CMD "git clone --branch %q -- %q %q"  "$BRANCH"  "$REPO"  "$DIR"
  net_retry "git clone gluon" "$CMD" \
    || abort "Klonen von Gluon gescheitert (git clone --branch $BRANCH $REPO). Netz pruefen oder von Hand nach \"$DIR\" klonen."
}

# Gibt den Pfad absolut aus, ohne dass die Datei schon existieren muss. Ein
# relativer Pfad wird gegen das aktuelle Arbeitsverzeichnis aufgeloest, und das
# ist noch das, aus dem build.sh aufgerufen wurde.
to_absolute_path ()
{
  local FILE_PATH="$1"

  if [[ $FILE_PATH == /* ]]; then
    echo "$FILE_PATH"
  else
    echo "$PWD/$FILE_PATH"
  fi
}

# Liest eine Konfigurationsdatei ein und bricht ab, wenn sie fehlt. Die drei
# Konfigurationen kommen ueber die Kommandozeile, ein falscher Pfad ist also ein
# Fehler, fuer den sich das Anhalten lohnt, statt still auf die Vorgabewerte
# zurueckzufallen.
source_config_file ()
{
  local KIND="$1"
  local CONFIG_FILE="$2"

  if [ ! -f "$CONFIG_FILE" ]; then
    abort "Die $KIND-Konfiguration \"$CONFIG_FILE\" gibt es nicht."
  fi

  echo "Lese die $KIND-Konfiguration aus \"$CONFIG_FILE\" ..."
  source "$CONFIG_FILE"
}

# Liest die Build-Konfiguration: erst die eingebauten Vorgaben, dann die
# angegebene Datei, dann die optionalen hostlokalen Ueberschreibungen in
# build.local.conf.
load_build_config ()
{
  set_config_defaults
  source_config_file build "$1"

  # Hostlokale Ueberschreibungen, nicht in Git versioniert.
  local LOCAL_CONFIG_FILE="$SANDBOX_DIR/build.local.conf"

  # Fuer release_name_check: kam ein festes Release erst aus build.local.conf?
  SBRANCH_FROM_LOCAL=false
  local MODE_VORHER="$SBRANCH_MODE" FIXED_VORHER="$SBRANCH_FIXED"

  if [ -f "$LOCAL_CONFIG_FILE" ]; then
    echo "Lese die lokale Build-Konfiguration aus \"$LOCAL_CONFIG_FILE\" ..."
    source "$LOCAL_CONFIG_FILE"
    if [ "$SBRANCH_MODE" != "$MODE_VORHER" ] || [ "$SBRANCH_FIXED" != "$FIXED_VORHER" ]; then
      SBRANCH_FROM_LOCAL=true
    fi
  fi
}

# Liest die Target-Konfiguration, die nur GLUON_TARGETS enthaelt.
load_targets_config ()
{
  GLUON_TARGETS=()
  source_config_file target "$1"

  if (( ${#GLUON_TARGETS[@]} == 0 )); then
    abort "GLUON_TARGETS ist leer in \"$1\"."
  fi
}

# Liest die Domain-Konfiguration: welche sites-Datei gilt und welche ihrer
# Domains gebaut werden.
load_domains_config ()
{
  SITES_FILE=""
  DOMAINS_INCLUDE=( all )
  DOMAINS_EXCLUDE=()

  source_config_file domain "$1"

  if [ -z "$SITES_FILE" ]; then
    abort "SITES_FILE ist in \"$1\" nicht gesetzt."
  fi

  # Ein relatives SITES_FILE wird gegen SANDBOX_DIR aufgeloest, das
  # Konfigurationsverzeichnis (aus dem build.sh gestartet wird), und sofort
  # absolut gemacht: spaetere cd im Lauf aendern daran nichts mehr.
  if [[ $SITES_FILE != /* ]]; then
    SITES_FILE="$SANDBOX_DIR/$SITES_FILE"
  fi

  if [ ! -f "$SITES_FILE" ]; then
    abort "Die in \"$1\" genannte sites-Datei \"$SITES_FILE\" gibt es nicht."
  fi

  if (( ${#DOMAINS_INCLUDE[@]} == 0 )); then
    abort "DOMAINS_INCLUDE ist leer in \"$1\". Mit ( all ) wird jede Domain gebaut."
  fi
}

# Entscheidet, ob eine Domain der sites-Datei gebaut wird. Domains werden ueber
# ihren Template-Namen angesprochen, das einzige Feld, das je Zeile eindeutig
# ist: key- und nokeys-Variante einer Domain tragen denselben site_code.
# DOMAINS_EXCLUDE gewinnt gegen DOMAINS_INCLUDE.
domain_is_selected ()
{
  local TEMPLATE_NAME="$1"
  local ENTRY

  for ENTRY in "${DOMAINS_EXCLUDE[@]}"; do
    if [[ $ENTRY == "$TEMPLATE_NAME" ]]; then
      return 1
    fi
  done

  for ENTRY in "${DOMAINS_INCLUDE[@]}"; do
    if [[ $ENTRY == all || $ENTRY == "$TEMPLATE_NAME" ]]; then
      return 0
    fi
  done

  return 1
}

# Meldet Eintraege in DOMAINS_INCLUDE und DOMAINS_EXCLUDE, die zu keiner Zeile
# der sites-Datei passen. Ohne das baute ein Tippfehler still die falsche
# Auswahl.
check_domain_selection ()
{
  local -a UNKNOWN=()
  local ENTRY
  local SEEN

  for ENTRY in "${DOMAINS_INCLUDE[@]}" "${DOMAINS_EXCLUDE[@]}"; do
    if [[ $ENTRY == all ]]; then
      continue
    fi

    SEEN=false

    for TEMPLATE_NAME in "${ALL_TEMPLATE_NAMES_IN_FILE[@]}"; do
      if [[ $TEMPLATE_NAME == "$ENTRY" ]]; then
        SEEN=true
        break
      fi
    done

    if [ "$SEEN" = false ]; then
      UNKNOWN+=( "$ENTRY" )
    fi
  done

  if (( ${#UNKNOWN[@]} != 0 )); then
    abort "Diese Domains nennt die Domain-Konfiguration, in \"$SITES_FILE\" kommen sie aber nicht vor: ${UNKNOWN[*]}"
  fi
}

# Bestimmt den Versionsstring der Firmware, siehe SBRANCH_MODE in build.conf.
determine_sbranch ()
{
  local SITES_FILE="$1"

  case "$SBRANCH_MODE" in

    fixed)
      if [ -z "$SBRANCH_FIXED" ]; then
        abort "SBRANCH_MODE ist \"fixed\", aber SBRANCH_FIXED ist leer."
      fi
      SBRANCH="$SBRANCH_FIXED"
      ;;

    date)
      # Das Datum, gefolgt von den ersten 3 Zeichen des Release-Branches der
      # ersten Site in der sites-Datei, ergibt etwa "26030610sta".
      local RELBRANCH_PREFIX
      # "grep -m1" statt "| head -1": head schliesst die Pipe nach der ersten
      # Zeile, der schreibende grep bekommt dann SIGPIPE und endet mit 141.
      # Zusammen mit pipefail und errexit bricht das den Bau ab - je nach
      # Zeitverhalten, also sporadisch. grep hoert von sich aus auf.
      RELBRANCH_PREFIX="$(grep -m1 -v -e '^#' -e '^[[:space:]]*$' -- "$SITES_FILE" | cut -c1-3)"
      SBRANCH="$(date +%y%m%d%H)$RELBRANCH_PREFIX"
      ;;

    datetime)
      SBRANCH="$(date +%Y%m%d%H%M)"
      ;;

    *)
      abort "Ungueltiger SBRANCH_MODE \"$SBRANCH_MODE\". Gueltig sind: fixed, date, datetime."
      ;;

  esac

  # Bei --resume gilt der Wert aus der Zustandsdatei (state_resume nennt ihn);
  # der hier frisch berechnete wuerde sonst eine Version anzeigen, die gar
  # nicht gebaut wird.
  if [ "$RESUME" = true ]; then
    echo "Firmware-Version (SBRANCH): aus dem abgebrochenen Lauf uebernommen (--resume), siehe unten."
  else
    echo "Firmware-Version (SBRANCH): $SBRANCH"
  fi
}

# Ein Release-Name gehoert genau einem Bau (Entscheidung 18.11.2026). Anlass: ein
# Multi-Domain-Testbau lief unter dem Namen des ausgerollten Single-Domain-
# stable, weil SBRANCH_FIXED in einer liegengebliebenen build.local.conf
# stand. Karte, Statistik und Fehlersuche warfen danach beide zusammen.
#
# Abgebrochen wird, wenn der Name schon vorkommt
#   - in einem fertigen Lauf unter images/ (Imagename gluon-*-<Name>-*),
#   - in einem veroeffentlichten Manifest: je Zweig aus RELEASE_CHECK_BRANCHES
#     alle Verzeichnisse unter RELEASE_CHECK_URL/<zweig>/ (aus der
#     Verzeichnisseite), dort sysupgrade/<zweig>.manifest; gilt nur, wenn
#     Zeile 1 mit BRANCH= beginnt (der Server liefert Fehlseiten mit 200).
# Das gilt auch fuer SBRANCH_MODE=fixed. Bei --resume nicht: der Name stammt
# dann aus der Zustandsdatei dieses Laufs.
#
# Ausnahme nur ueber die Kommandozeile, nicht ueber eine Datei, die liegen
# bleibt: REBUILD_EXISTING_RELEASE=1 ../build.sh ...  Gedacht fuer den
# seltenen Nachbau eines vergessenen Targets fuer einen Feldstand. Auch dann
# muss jede Variante dieses Baus (site_code aus templates/<T>/site.conf, Zweig
# aus der sites-Datei) im Feldstand schon vorkommen; ein Multi-Domain-Bau mit
# dem Namen eines Single-Domain-Stands bleibt gesperrt. Welche Targets im
# Feldstand fehlen, laesst sich vor dem Bau nicht pruefen (Target -> Geraete
# ergibt erst der Bau): Hochladen duerfen nur die fehlenden, ein
# veroeffentlichtes Image wird nie ueberschrieben.
#
# Ein festes Release aus build.local.conf muss zusaetzlich auf der
# Kommandozeile bestaetigt werden: CONFIRM_SBRANCH_FIXED=<Name>.
release_name_check ()
{
  [ "$RESUME" = true ] && return 0

  if [ "$SBRANCH_MODE" = fixed ]; then
    echo "################################################################"
    if [ "$SBRANCH_FROM_LOCAL" = true ]; then
      echo "# Release fest auf $SBRANCH aus build.local.conf"
    else
      echo "# Release fest auf $SBRANCH (SBRANCH_MODE=fixed)"
    fi
    echo "################################################################"
    if [ "$SBRANCH_FROM_LOCAL" = true ] && [ "${CONFIRM_SBRANCH_FIXED:-}" != "$SBRANCH" ]; then
      abort "Der Release-Name \"$SBRANCH\" ist durch build.local.conf fest vorgegeben. Ist das gewollt, auf der Kommandozeile bestaetigen: CONFIRM_SBRANCH_FIXED=$SBRANCH <build.sh-Aufruf>. Sonst SBRANCH_MODE/SBRANCH_FIXED aus build.local.conf entfernen."
    fi
  fi

  local -a FUNDE=()
  local -A VORHANDEN=()   # "<zweig> <site_code>" des Feldstands
  local F

  F="$(find "$SANDBOX_DIR/images" -maxdepth 6 -path "$SANDBOX_DIR/images/running" -prune \
         -o -name "gluon-*-$SBRANCH-*" -print 2>/dev/null | head -n 1 || true)"
  [ -n "$F" ] && FUNDE+=( "fertiger Lauf: ${F#"$SANDBOX_DIR"/}" )

  if [ -n "$RELEASE_CHECK_URL" ]; then
    command -v curl >/dev/null 2>&1 || abort "RELEASE_CHECK_URL ist gesetzt, aber curl fehlt."
    local ZWEIG LISTE VERZ M ZEILE SITE
    local -i GEPRUEFT=0
    for ZWEIG in $RELEASE_CHECK_BRANCHES; do
      LISTE="$(curl -fsS -m 20 --retry 3 "$RELEASE_CHECK_URL/$ZWEIG/")" \
        || abort "Release-Pruefung: \"$RELEASE_CHECK_URL/$ZWEIG/\" laesst sich nicht lesen. Ohne das laesst sich der Release-Name nicht gegen die veroeffentlichte Firmware pruefen."
      for VERZ in $(printf '%s\n' "$LISTE" | grep -o "href=\"[^\"]*/$ZWEIG/[^\"/?#]*\"" \
                      | sed -e 's/^href="//' -e 's/"$//' -e 's#.*/##' | sort -u || true); do
        M="$(curl -fsS -m 20 --retry 2 "$RELEASE_CHECK_URL/$ZWEIG/$VERZ/sysupgrade/$ZWEIG.manifest" 2>/dev/null)" || continue
        case "${M%%$'\n'*}" in BRANCH=*) ;; *) continue ;; esac   # Zeile 1 muss BRANCH= sein
        GEPRUEFT+=1
        while read -r ZEILE; do
          SITE="${ZEILE#gluon-}"
          SITE="${SITE%%-"$SBRANCH"-*}"
          VORHANDEN["$ZWEIG $SITE"]=1
        done < <(printf '%s\n' "$M" | awk -v r="$SBRANCH" 'NF >= 4 && $2 == r { print $NF }' | sort -u)
        if printf '%s\n' "$M" | awk -v r="$SBRANCH" 'NF >= 4 && $2 == r { f = 1 } END { exit !f }'; then
          FUNDE+=( "veroeffentlicht: $RELEASE_CHECK_URL/$ZWEIG/$VERZ/sysupgrade/$ZWEIG.manifest" )
        fi
      done
    done
    echo "Release-Pruefung: $GEPRUEFT veroeffentlichte Manifeste von $RELEASE_CHECK_URL gelesen ($RELEASE_CHECK_BRANCHES)."
  else
    echo "Release-Pruefung: RELEASE_CHECK_URL ist leer, nur gegen die fertigen Laeufe unter images/ geprueft."
  fi

  if (( ${#FUNDE[@]} == 0 )); then
    echo "Release-Pruefung: \"$SBRANCH\" ist noch nicht vergeben."
    return 0
  fi

  printf 'Release-Name "%s" gibt es schon:\n' "$SBRANCH"
  printf '  %s\n' "${FUNDE[@]:0:10}"
  (( ${#FUNDE[@]} > 10 )) && echo "  ... und $(( ${#FUNDE[@]} - 10 )) weitere"

  if [ "${REBUILD_EXISTING_RELEASE:-}" != 1 ]; then
    abort "Der Release-Name \"$SBRANCH\" ist schon vergeben (siehe oben). Ein Build darf ihn nicht wiederverwenden. Vergessene Targets fuer eine bestehende Release nachbauen: REBUILD_EXISTING_RELEASE=1 auf der Kommandozeile."
  fi

  # Nachbau: jede Variante dieses Baus muss es im Feldstand schon geben.
  local -i I
  local T CODE
  local -a FEHLT=()
  for (( I = 0; I < ${#ALL_SITE_TEMPLATE_NAMES[@]}; I += 1 )); do
    T="${ALL_SITE_TEMPLATE_NAMES[$I]}"
    CODE="$(sed -n "s/^[[:space:]]*site_code[[:space:]]*=[[:space:]]*'\([^']*\)'.*/\1/p" \
              "$SANDBOX_DIR/templates/$T/site.conf" 2>/dev/null | head -n 1)"
    CODE="${CODE//SITECODE/${ALL_SITE_CODES[$I]}}"
    CODE="${CODE//DOMAINNR/${ALL_SITE_DOMAIN_NRS[$I]}}"
    CODE="${CODE//SITESMALL/${ALL_SITE_SITE_SMALLS[$I]}}"
    CODE="${CODE//SITEBIG/${ALL_SITE_SITE_BIGS[$I]}}"
    CODE="${CODE//FFPREFIX/${ALL_SITE_FF_PREFIXS[$I]}}"
    CODE="${CODE//METAPREFIX/${ALL_SITE_META_PREFIXS[$I]}}"
    if [ -z "$CODE" ] || [[ "$CODE" =~ [A-Z]{4,} ]] \
       || [ -z "${VORHANDEN["${ALL_SITE_RELBRANCHES[$I]} $CODE"]:-}" ]; then
      FEHLT+=( "${ALL_SITE_RELBRANCHES[$I]} ${CODE:-?} ($T)" )
    fi
  done
  if (( ${#FEHLT[@]} != 0 )); then
    printf 'Nicht im veroeffentlichten Release "%s" (Branch, site_code):\n' "$SBRANCH"
    printf '  %s\n' "${FEHLT[@]:0:10}"
    abort "REBUILD_EXISTING_RELEASE=1 baut nur Targets fuer dieselbe Variante (site_code und Branch) wie das veroeffentlichte Release nach; dieser Build weicht ab (siehe oben). Eine andere Variante braucht einen eigenen Release-Namen."
  fi

  echo "################################################################"
  echo "# Nachbau fuer bestehende Release $SBRANCH, Targets: ${*:-alle aus der targets-Datei}"
  echo "# Nur fehlende Targets hochladen, nie ein veroeffentlichtes Image"
  echo "# ueberschreiben."
  echo "################################################################"
  RELEASE_REBUILD_NOTE="Nachbau fuer bestehende Release $SBRANCH, Targets: ${*:-alle aus der targets-Datei}"
}

# Kopiert GLUON_TARGETS nach ENABLED_TARGETS, ohne die Eintraege, die mit
# fuehrendem "-" abgeschaltet sind.
get_enabled_targets ()
{
  ENABLED_TARGETS=()

  local TARGET

  for TARGET in "${GLUON_TARGETS[@]}"; do
    if [[ $TARGET == -* ]]; then
      continue
    fi
    ENABLED_TARGETS+=( "$TARGET" )
  done

  if (( ${#ENABLED_TARGETS[@]} == 0 )); then
    abort "Keine Targets aktiviert. GLUON_TARGETS in der Target-Konfiguration (targets.conf) pruefen."
  fi
}
generate_site_config ()
{
  local RELBRANCH="${1}"
  local GLUONBRANCH="${2}"
  local TEMPLATE_NAME="${3}"
  local SITE_CODE="${4}"
  local DOMAIN_NR="${5}"
  local SITE_SMALL="${6}"
  local SITE_BIG="${7}"
  local FF_PREFIX="${8}"
  local META_PREFIX="${9}"
  local MESH_SSID="${10}"
  local DOMAIN_NAME="${11}"
  local SUPERNODE_DEFAULT="${12}"
  local V4_PREFIX="${13}"
  local V6_PREFIX="${14}"
  local WIFICH_24="${15}"
  local WIFICH_5="${16}"
  local MAP_LAT="${17}"
  local MAP_LON="${18}"
  local MAP_ZOOM="${19}"
  local DOMAIN_HASH="${20}"
  local META_NAME="${21}"
  local META_WEBSITE="${22}"
  local MAP_WEBSITE="${23}"
  local FWWEBSITE_HOST="${24}"
  local FWWEBSITE_TLD="${25}"
  local OPKG_FQDN="${26}"
  local SUPERNODE_TLD="${27}"
  local DOMAIN_REGION_DE="${28}"
  local DOMAIN_REGION_EN="${29}"
  local SETUP_SKIP="${30}"
  local KEY_FILE_SIGN="${31}"
  local KEY_FILE_SSH="${32}"
  local DOMAIN_LONGNAME="${33}"

  echo "Erzeuge Site $SITE_CODE..."

  local DIR="assembled/$TEMPLATE_NAME/$SITE_CODE"

  mkdir -p "assembled/$TEMPLATE_NAME"
  cp -r -L "templates/$TEMPLATE_NAME" "$DIR"

  replace_string_in_files "$DIR" SBRANCH          "$SBRANCH"
  replace_string_in_files "$DIR" RELBRANCH        "$RELBRANCH"
  replace_string_in_files "$DIR" GLUONBRANCH      "$GLUONBRANCH"
  replace_string_in_files "$DIR" SITECODE         "$SITE_CODE"
  replace_string_in_files "$DIR" DOMAINNR         "$DOMAIN_NR"
  replace_string_in_files "$DIR" SITESMALL        "$SITE_SMALL"
  replace_string_in_files "$DIR" SITEBIG          "$SITE_BIG"
  replace_string_in_files "$DIR" FFPREFIX         "$FF_PREFIX"
  replace_string_in_files "$DIR" METAPREFIX       "$META_PREFIX"
  replace_string_in_files "$DIR" MESHSSID         "$MESH_SSID"
  replace_string_in_files "$DIR" DOMAINNAME       "$(echo $DOMAIN_NAME|sed -e 's/_/\ /g')"
  replace_string_in_files "$DIR" SUPERNODEDEFAULT "$SUPERNODE_DEFAULT"
  replace_string_in_files "$DIR" V4PREFIX         "$V4_PREFIX"
  replace_string_in_files "$DIR" V6PREFIX         "$V6_PREFIX"
  replace_string_in_files "$DIR" WIFICH24         "$WIFICH_24"
  replace_string_in_files "$DIR" WIFICH5          "$WIFICH_5"
  replace_string_in_files "$DIR" MAPLAT           "$MAP_LAT"
  replace_string_in_files "$DIR" MAPLON           "$MAP_LON"
  replace_string_in_files "$DIR" MAPZOOM          "$MAP_ZOOM"
  replace_string_in_files "$DIR" DOMAINHASH       "$DOMAIN_HASH"
  replace_string_in_files "$DIR" METANAME         "$(echo $META_NAME|sed -e 's/_/\ /g')"
  replace_string_in_files "$DIR" METAWEBSITE      "$META_WEBSITE"
  replace_string_in_files "$DIR" MAPWEBSITE       "$MAP_WEBSITE"
  replace_string_in_files "$DIR" FWWEBSITEHOST    "$FWWEBSITE_HOST"
  replace_string_in_files "$DIR" FWWEBSITETLD     "$FWWEBSITE_TLD"
  replace_string_in_files "$DIR" OPKGFQDN         "$OPKG_FQDN"
  replace_string_in_files "$DIR" SUPERNODETLD     "$SUPERNODE_TLD"
  replace_string_in_files "$DIR" DOMAINREGIONDE   "$(echo $DOMAIN_REGION_DE|sed -e 's/_/\ /g')"
  replace_string_in_files "$DIR" DOMAINREGIONEN   "$(echo $DOMAIN_REGION_EN|sed -e 's/_/\ /g')"
  replace_string_in_files "$DIR" SETUPSKIP        "$SETUP_SKIP"
  replace_string_in_files "$DIR" KEYFILESIGN      "$(cat buildkeys/$KEY_FILE_SIGN|sed ':a;N;$!ba;s/\n/\\n/g')"
  replace_string_in_files "$DIR" KEYFILESSH       "$(cat buildkeys/$KEY_FILE_SSH|sed ':a;N;$!ba;s/\n/\\n/g')"
  replace_string_in_files "$DIR" DOMAINLONGNAME   "$(echo $DOMAIN_LONGNAME|sed -e 's/_/\ /g')"

  # Das Log anlegen, oder leeren, falls es schon existiert.
  get_site_log_filename  "$TEMPLATE_NAME"  "$SITE_CODE"
  echo -n "" >"$LOG_FILENAME"
}


generate_all_site_configs ()
{
  echo "Erzeuge die Sites fuer sbranch $SBRANCH ..."

  rm -rf assembled

  local -i  index
  for (( index=0; index < ${#ALL_SITE_RELBRANCHES[@]}; index += 1 )); do
    generate_site_config "${ALL_SITE_RELBRANCHES[$index]}" \
                          "${ALL_SITE_GLUON_BRANCHES[$index]}" \
                          "${ALL_SITE_TEMPLATE_NAMES[$index]}" \
                          "${ALL_SITE_CODES[$index]}" \
                          "${ALL_SITE_DOMAIN_NRS[$index]}" \
                          "${ALL_SITE_SITE_SMALLS[$index]}" \
                          "${ALL_SITE_SITE_BIGS[$index]}" \
                          "${ALL_SITE_FF_PREFIXS[$index]}" \
                          "${ALL_SITE_META_PREFIXS[$index]}" \
                          "${ALL_SITE_MESH_SSIDS[$index]}" \
                          "${ALL_SITE_DOMAIN_NAMES[$index]}" \
                          "${ALL_SITE_SUPERNODE_DEFAULTS[$index]}" \
                          "${ALL_SITE_V4_PREFIXS[$index]}" \
                          "${ALL_SITE_V6_PREFIXS[$index]}" \
                          "${ALL_SITE_WIFICH_24S[$index]}" \
                          "${ALL_SITE_WIFICH_5S[$index]}" \
                          "${ALL_SITE_MAP_LATS[$index]}" \
                          "${ALL_SITE_MAP_LONS[$index]}" \
                          "${ALL_SITE_MAP_ZOOMS[$index]}" \
                          "${ALL_SITE_DOMAIN_HASHS[$index]}" \
                          "${ALL_SITE_META_NAMES[$index]}" \
                          "${ALL_SITE_META_WEBSITES[$index]}" \
                          "${ALL_SITE_MAP_WEBSITES[$index]}" \
                          "${ALL_SITE_FWWEBSITE_HOSTS[$index]}" \
                          "${ALL_SITE_FWWEBSITE_TLDS[$index]}" \
                          "${ALL_SITE_OPKG_FQDNS[$index]}" \
                          "${ALL_SITE_SUPERNODE_TLDS[$index]}" \
                          "${ALL_SITE_DOMAIN_REGION_DES[$index]}" \
                          "${ALL_SITE_DOMAIN_REGION_ENS[$index]}" \
                          "${ALL_SITE_SETUP_SKIPS[$index]}" \
                          "${ALL_SITE_KEY_FILE_SIGNS[$index]}" \
                          "${ALL_SITE_KEY_FILE_SSHS[$index]}" \
                          "${ALL_SITE_DOMAIN_LONGNAMES[$index]}"
  done

  echo "Sites erzeugt."
}

append_quoted_arg ()
{
  local APPEND_TO_VAR_NAME="$1"
  local APPEND_ARG_NAME="$2"
  local APPEND_PATH="$3"

  printf -v "$APPEND_TO_VAR_NAME"  "%s $APPEND_ARG_NAME=%q"  "${!APPEND_TO_VAR_NAME}"  "$APPEND_PATH"
}

# Setzt die make-Argumente fuer eine Site in der Variablen ARGS des Aufrufers
# zusammen.
build_make_args ()
{
  local RELBRANCH="$1"
  local TEMPLATE_NAME="$2"
  local SITE_CODE="$3"

  ARGS=""

  append_quoted_arg  ARGS  GLUON_SITEDIR    "$SANDBOX_DIR/assembled/$TEMPLATE_NAME/$SITE_CODE"
  append_quoted_arg  ARGS  GLUON_IMAGEDIR   "$SANDBOX_DIR/images/running/$TEMPLATE_NAME/$SITE_CODE"
  # Die Paketausgabe liegt im Laufverzeichnis, nicht im Gluon-Baum: sie wandert
  # beim abschliessenden Umbenennen mit nach images-<ts>/packages - genau
  # dorthin, wo sie frueher erst per mv am Ende hinkam. Vor allem aber liegt sie
  # damit ausserhalb eines Overlays, das ein Worker am Ende verwirft.
  #
  # GLUON_MODULEDIR stand hier ebenfalls, wird aber von Gluon 2023.2 nicht mehr
  # gelesen (kein Treffer im Makefile oder in scripts/) - ein Ueberbleibsel
  # aelterer Versionen, darum entfernt.
  append_quoted_arg  ARGS  GLUON_PACKAGEDIR "$SANDBOX_DIR/images/running/packages"
  append_quoted_arg  ARGS  GLUON_SITE_VERSION "$GLUON_SITE_VERSION"
  # BROKEN=1 laesst Gluon auch die als broken markierten Geraete mitbauen.
  append_quoted_arg  ARGS  BROKEN "$BROKEN"

  if [ "$BUILD_LOG" = true ]; then
    append_quoted_arg  ARGS  BUILD_LOG "1"
  fi

  # Autoupdater, siehe die Gluon-Dokumentation zu 2023.2.x (user/getting_started):
  # GLUON_AUTOUPDATER_ENABLED ist die Vorgabe zur Bauzeit fuer neu installierte
  # Knoten, GLUON_AUTOUPDATER_BRANCH ueberschreibt den Branch aus site.conf und
  # bestimmt zugleich den Branch, fuer den "make manifest" ein Manifest erzeugt.
  # Das alte GLUON_BRANCH ist veraltet und wird bewusst nicht mehr gesetzt.
  if [ "$AUTOUPDATER_ENABLED" = true ]; then
    append_quoted_arg  ARGS GLUON_AUTOUPDATER_ENABLED "1"
  else
    append_quoted_arg  ARGS GLUON_AUTOUPDATER_ENABLED "0"
  fi
  append_quoted_arg  ARGS GLUON_AUTOUPDATER_BRANCH "$RELBRANCH"
}

# --------------------------------------------------------------------------
# Zustand eines Laufs, damit ein abgebrochener Bau fortgesetzt werden kann
#
# Der Bau schreibt seine Images nach images/running und benennt das Verzeichnis
# erst ganz am Ende nach images/images-<epoch> um. Ein liegengebliebenes
# images/running heisst deshalb: der Lauf ist nicht durchgelaufen. Genau daran
# wird ein Resume erkannt, und die Zustandsdatei liegt darin - sie entsteht und
# verschwindet also mit dem Lauf, ohne eigene Lebensdauer.
#
# Bis hierher war ein liegengebliebenes images/running still gefaehrlich: der
# naechste Lauf schrieb hinein und benannte am Ende alles zusammen um. Images
# aus zwei Laeufen mit verschiedenen SBRANCHes landeten in einem Verzeichnis,
# und das Manifest deckte nur einen davon ab. Ohne --resume bricht der Lauf
# jetzt ab, statt das stillschweigend zu tun.

STATE_FILE=""

# Eine Zeile fuer die patchrepos.local (private Patch-Repos), nur der Hash:
# .build-fingerprint liegt unter images/running und kann oeffentlich sein.
# Steht im Fingerabdruck des golden tree UND des Laufs. Bis 22.12.2026 fehlte
# sie im zweiten: nach einem neuen Pin setzte --resume-if-unchanged den alten
# Lauf fort, und nur die restlichen Targets bekamen den neuen Patchstand.
fingerprint_patchrepos_local ()
{
  [ -n "${PATCHREPOS_LOCAL_FILE:-}" ] || return 0
  echo "patchrepos.local=$(sha256sum <"$PATCHREPOS_LOCAL_FILE" | cut -d' ' -f1)"
}

# Kennzeichnet die Eingaben eines Laufs. Weicht der Fingerabdruck beim Resume
# ab, wurde in der Zwischenzeit etwas geaendert - dann wird abgelehnt, denn
# sonst mischten sich Images aus zwei Quellstaenden in einem Manifest.
#
# Erfasst wird, was in die Images eingeht: Templates, Patches, die vier
# Konfigurationsdateien und die Liste dessen, was gebaut werden soll. Bewusst
# nicht ueber "git status", denn dann haette schon ein Commit an docs/ oder eine
# Korrektur an build.sh selbst die Fortsetzung verweigert - beides aendert kein
# einziges Byte im Image.
#
# Ebenfalls nicht erfasst: SBRANCH, DATE_SUFFIX und GLUON_SITE_VERSION. Die
# gehoeren zum Lauf und werden uebernommen statt verglichen, sie waeren beim
# Resume ohnehin immer anders.
build_fingerprint ()
{
  local DIR
  for DIR in "$SANDBOX_DIR/templates" "$SANDBOX_DIR/patches"; do
    if [ ! -d "$DIR" ]; then
      abort "Der Fingerabdruck des Laufs braucht das Verzeichnis \"$DIR\", das es nicht gibt."
    fi
  done

  local LISTING
  LISTING="$( {
    echo "order=$BUILD_ORDER"
    echo "targets=${BUILD_TARGETS[*]}"
    echo "domains=${ALL_SITE_TEMPLATE_NAMES[*]}"

    local FILE
    for FILE in "$BUILD_CONF_FILE" \
                "$SANDBOX_DIR/build.local.conf" \
                "$TARGETS_CONF_FILE" \
                "$DOMAINS_CONF_FILE" \
                "$SITES_FILE"; do
      if [ -f "$FILE" ]; then
        echo "datei=$(basename -- "$FILE")"
        cat -- "$FILE"
      fi
    done
    fingerprint_patchrepos_local
    fingerprint_apk_key

    # Editorsicherungen ("modules~") liegen mit im Baum, gehen aber nicht in den
    # Bau ein. Sortiert, damit die Reihenfolge nicht vom Dateisystem abhaengt.
    find -L "$SANDBOX_DIR/templates" "$SANDBOX_DIR/patches" \
         -type f  ! -name '*~'  -print0 \
      | sort --zero-terminated \
      | xargs --null --no-run-if-empty sha256sum
  } )"

  # Faende find nichts, waere der Fingerabdruck der immergleiche Hash der drei
  # Kopfzeilen - und jede Fortsetzung ginge durch, egal was sich geaendert hat.
  local -i FILE_COUNT
  FILE_COUNT="$(grep -c '^[0-9a-f]\{64\}  ' <<< "$LISTING" || true)"
  if (( FILE_COUNT == 0 )); then
    abort "Der Fingerabdruck des Laufs hat unter \"$SANDBOX_DIR/templates\" und \"$SANDBOX_DIR/patches\" gar keine Datei gefunden."
  fi

  sha256sum <<< "$LISTING" | cut -d" " -f1
}

# Dieselben Eingaben wie build_fingerprint, aber als Liste je Posten, damit
# sich bei einem abgelehnten --resume sagen laesst, WAS sich geaendert hat.
# Die Konfigurationsdateien stehen hier nur mit ihrem Hash, nicht mit Inhalt:
# die Liste liegt in images/running/, und das ist je nach Host ueber einen
# Webserver lesbar (build.local.conf gehoert dort nicht hin).
# build_fingerprint selbst bleibt unveraendert, sonst liesse sich ein mit
# einem aelteren build.sh unterbrochener Lauf nicht mehr fortsetzen.
fingerprint_details ()
{
  echo "order=$BUILD_ORDER"
  echo "targets=${BUILD_TARGETS[*]}"
  echo "domains=${ALL_SITE_TEMPLATE_NAMES[*]}"
  local FILE
  for FILE in "$BUILD_CONF_FILE" \
              "$SANDBOX_DIR/build.local.conf" \
              "$TARGETS_CONF_FILE" \
              "$DOMAINS_CONF_FILE" \
              "$SITES_FILE"; do
    if [ -f "$FILE" ]; then
      echo "datei=$(basename -- "$FILE") $(sha256sum -- "$FILE" | cut -d" " -f1)"
    fi
  done
  fingerprint_patchrepos_local
  fingerprint_apk_key
  find -L "$SANDBOX_DIR/templates" "$SANDBOX_DIR/patches" \
       -type f  ! -name '*~'  -print0 \
    | sort --zero-terminated \
    | xargs --null --no-run-if-empty sha256sum \
    | sed "s|  $SANDBOX_DIR/|  |"
}

# Vergleicht die gespeicherte Detailliste mit der aktuellen und gibt die
# Unterschiede aus, hoechstens 20 Zeilen.
explain_fingerprint_change ()
{
  local OLD="$1"
  if [ ! -f "$OLD" ]; then
    echo "  (Keine Einzelheiten: der Lauf wurde von einem aelteren build.sh ohne .build-fingerprint gestartet.)"
    return 0
  fi
  fingerprint_details | awk -v old="$OLD" '
    function key(l) { if (l ~ /^[0-9a-f]{64}  /) return substr(l, 67)
                      if (l ~ /^datei=/) { split(l, a, " "); return a[1] }
                      return substr(l, 1, index(l, "=") - 1) }
    function show(k) { return (k ~ /^datei=/) ? substr(k, 7) : k }
    function val(l) { if (l ~ /^[0-9a-f]{64}  /) return substr(l, 1, 64)
                      if (l ~ /^datei=/) { split(l, a, " "); return a[2] }
                      return substr(l, index(l, "=") + 1) }
    BEGIN { while ((getline l < old) > 0) { k = key(l); o[k] = val(l); ord[++n] = k } }
    { k = key($0); v = val($0); seen[k] = 1
      if (!(k in o))       out[++m] = "  neu:       " show(k)
      else if (o[k] != v) {
        if (k ~ /^(order|targets|domains)$/) out[++m] = "  " k ": " o[k] " -> " v
        else out[++m] = "  geaendert: " show(k)
      } }
    END { for (i = 1; i <= n; i++) if (!(ord[i] in seen)) out[++m] = "  entfernt:  " show(ord[i])
          for (i = 1; i <= m && i <= 20; i++) print out[i]
          if (m > 20) print "  ... und " (m - 20) " weitere"
          if (m == 0) print "  (Kein Unterschied in der Detailliste, obwohl der Fingerabdruck abweicht - sollte nicht vorkommen.)" }'
}

state_init ()
{
  local RUNNING_DIR="$SANDBOX_DIR/images/running"
  STATE_FILE="$RUNNING_DIR/.build-state"

  mkdir -p "$RUNNING_DIR"

  # Erst in eine Variable: in der Ersetzung unten wuerde ein Fehlschlag von
  # errexit nicht bemerkt, und die Datei enthielte einen leeren Fingerabdruck.
  local FINGERPRINT
  FINGERPRINT="$(build_fingerprint)"

  {
    echo "# State of a running build.sh run. Removed when the run completes and"
    echo "# the directory gets its final name."
    echo "sbranch=$SBRANCH"
    echo "date_suffix=$DATE_SUFFIX"
    echo "site_version=$GLUON_SITE_VERSION"
    echo "domains=${#ALL_SITE_TEMPLATE_NAMES[@]}"
    echo "targets=${#BUILD_TARGETS[@]}"
    echo "steps=$(( ${#ALL_SITE_TEMPLATE_NAMES[@]} * ${#BUILD_TARGETS[@]} ))"
    echo "fingerprint=$FINGERPRINT"
    echo "started=$(date --iso-8601=seconds)"
  } > "$STATE_FILE"
  fingerprint_details > "$RUNNING_DIR/.build-fingerprint"
  sync
}

# Uebernimmt SBRANCH und DATE_SUFFIX aus der Zustandsdatei. Beide muessen ueber
# den ganzen Bau gleich bleiben: SBRANCH steht im Imagenamen und im Manifest
# und wechselt bei SBRANCH_MODE=date stuendlich, DATE_SUFFIX benennt das
# Ausgabeverzeichnis, GLUON_SITE_VERSION steht in der site.conf und wechselt
# taeglich. Neu berechnet ergaeben sie einen Lauf mit zwei Release-Strings.
state_resume ()
{
  local RUNNING_DIR="$SANDBOX_DIR/images/running"
  STATE_FILE="$RUNNING_DIR/.build-state"

  if [ ! -f "$STATE_FILE" ]; then
    abort "\"$RUNNING_DIR\" existiert, aber ohne Zustandsdatei: es stammt aus einem Lauf eines aelteren build.sh ohne Resume-Unterstuetzung. Mit --restart neu anfangen oder das Verzeichnis von Hand entfernen."
  fi

  local OLD_FINGERPRINT NEW_FINGERPRINT
  OLD_FINGERPRINT="$(sed -n 's/^fingerprint=//p' "$STATE_FILE")"
  NEW_FINGERPRINT="$(build_fingerprint)"

  if [ "$OLD_FINGERPRINT" != "$NEW_FINGERPRINT" ]; then
    echo "Was sich seit dem abgebrochenen Lauf geaendert hat:"
    explain_fingerprint_change "$RUNNING_DIR/.build-fingerprint"
    abort "Dieser Lauf laesst sich nicht fortsetzen: die Eingaben haben sich seit dem Abbruch geaendert - die Templates, die Patches, eine der Konfigurationsdateien oder die Target- oder Domainliste. Images aus zwei verschiedenen Quellstaenden gehoeren nicht unter ein Manifest. Mit --restart neu anfangen (entfernt \"$RUNNING_DIR\" und meldet, was weggeworfen wird) oder das Verzeichnis von Hand entfernen."
  fi

  SBRANCH="$(sed -n 's/^sbranch=//p' "$STATE_FILE")"
  DATE_SUFFIX="$(sed -n 's/^date_suffix=//p' "$STATE_FILE")"
  GLUON_SITE_VERSION="$(sed -n 's/^site_version=//p' "$STATE_FILE")"

  [ -n "$SBRANCH" ] || abort "Die Zustandsdatei hat kein sbranch."
  [ -n "$DATE_SUFFIX" ] || abort "Die Zustandsdatei hat kein date_suffix."
  [ -n "$GLUON_SITE_VERSION" ] || abort "Die Zustandsdatei hat kein site_version."

  # "make clean" wuerde genau das wegwerfen, worauf fortgesetzt werden soll.
  if [ "$MAKECLEAN" = true ]; then
    echo "MAKECLEAN fuer den fortgesetzten Lauf abgeschaltet: es wuerde genau den Baum loeschen, auf dem fortgesetzt wird."
    MAKECLEAN=false
  fi

  local -i DONE_BUILDS DONE_DOMAINS
  DONE_BUILDS="$(  grep -c "^build	"    "$STATE_FILE" || true )"
  DONE_DOMAINS="$( grep -c "^finalize	" "$STATE_FILE" || true )"

  echo "Setze den Lauf fort, gestartet $(sed -n 's/^started=//p' "$STATE_FILE")."
  echo "  Release:      $SBRANCH"
  echo "  Site-Version: $GLUON_SITE_VERSION"
  echo "  Ausgabe:      images-$DATE_SUFFIX"
  echo "  Erledigt:     $DONE_BUILDS von $(( ${#ALL_SITE_TEMPLATE_NAMES[@]} * ${#BUILD_TARGETS[@]} )) Einheiten Domain x Target, $DONE_DOMAINS von ${#ALL_SITE_TEMPLATE_NAMES[@]} Domains abgeschlossen"

  echo "resumed=$(date --iso-8601=seconds)" >> "$STATE_FILE"
  sync
}

# Angehaengt wird erst NACH einer fertigen Einheit: ein harter Abbruch
# mittendrin darf sie nicht als erledigt hinterlassen. Lieber einmal zu viel
# bauen als ein halbes Image ausliefern.
#
# Das "sync" ist der eigentliche Punkt der Uebung. Genau der Fall, fuer den es
# den Resume gibt - die USV meldet fuenf Minuten und der Hypervisor faehrt
# herunter -, ist auch der Fall, in dem ein noch im Seitencache haengender
# Anhang verloren ginge. Es faellt einmal je fertigem Target an, also im
# Minutenabstand.
state_mark ()
{
  local KIND="$1" TEMPLATE_NAME="$2" SITE_CODE="$3" TARGET="${4:--}"
  [ -n "$STATE_FILE" ] || return 0
  printf '%s\t%s\t%s\t%s\n' "$KIND" "$TEMPLATE_NAME" "$SITE_CODE" "$TARGET" >> "$STATE_FILE"
  sync
}

state_has ()
{
  local KIND="$1" TEMPLATE_NAME="$2" SITE_CODE="$3" TARGET="${4:--}"
  [ -n "$STATE_FILE" ] || return 1
  # -x, damit die Zeile ganz passen muss: ein Teiltreffer haette ein Target
  # als erledigt gelesen, dessen Name nur der Anfang eines anderen ist.
  grep -qxF "$(printf '%s\t%s\t%s\t%s' "$KIND" "$TEMPLATE_NAME" "$SITE_CODE" "$TARGET")" "$STATE_FILE"
}


# Woran ein Netzproblem in der Ausgabe eines Schritts zu erkennen ist: curl,
# wget, git, OpenWrts download.pl und der Resolver.
NET_ERROR_REGEX='Could not resolve host|Temporary failure in name resolution|unable to resolve host address|Name or service not known|No address associated with hostname|Network is unreachable|Connection timed out|Failed to connect to|fatal: unable to access|Could not read from remote repository|No more mirrors to try|Download failed'

# Sekunden, die der letzte net_retry-Aufruf mit Warten verbracht hat. Der
# Bauschritt zieht sie von seiner Bauzeit ab, sonst stuende ein Schlaf in
# BUILD_TIMES_FILE und verzerrte Warteschlange und Empfehlung.
NET_RETRY_WAITED=0

# Ist das Netz da? Namensaufloesung UND eine TCP-Verbindung zu NET_CHECK_HOST.
# Die Aufloesung allein genuegt nicht: faellt die Leitung hinter dem Router
# aus, antwortet dessen DNS-Cache oft noch eine Weile.
net_ok ()
{
  getent hosts "$NET_CHECK_HOST" >/dev/null 2>&1 &&
    timeout 15 bash -c ': < "/dev/tcp/$1/443"' _ "$NET_CHECK_HOST" >/dev/null 2>&1
}

# Meldung von net_retry. Mit Uhrzeit, weil sie ausserhalb von timestamp_lines
# steht, und beim Bauschritt zusaetzlich in dessen Log, damit dort sichtbar
# ist, warum make mehrfach anlaeuft. LOG kommt aus net_retry.
net_say ()
{
  echo "[$(date +%H:%M:%S)] $*"
  if [ -n "${LOG:-}" ]; then
    echo "[$(date +%H:%M:%S)] build.sh: $*" >> "$LOG"
  fi
}

# Fuehrt einen Schritt aus, der am Netz haengt, und uebersteht einen
# Netzausfall.
#
#   net_retry <beschreibung> <befehl> [<logdatei>]
#
# <befehl> laeuft per eval in einer Subshell mit errexit. Ohne <logdatei>
# faengt net_retry die Ausgabe selbst mit. Mit <logdatei> schreibt der Befehl
# selbst dorthin (der Bauschritt), durchsucht wird dann nur, was der jeweilige
# Versuch angehaengt hat. Ein Befehl aus mehreren Schritten verlangt einen
# Aufruf als einfache Anweisung, nicht hinter "if", "||" oder "&&": dort
# ignoriert bash errexit auch in der Subshell, er liefe nach einem Fehler
# weiter. Bei einem einzelnen Kommando ist "net_retry ... || abort" in Ordnung.
#
# Nach einem Fehler:
#
# 1. Steht kein Netzfehler in der Ausgabe und ist NET_CHECK_HOST erreichbar,
#    gibt net_retry sofort auf. Ein Compilerfehler oder ein Patch, der nicht
#    passt, wird durch Warten nicht besser.
# 2. Sonst bis zu DOWNLOAD_ATTEMPTS Versuche im Abstand von
#    DOWNLOAD_RETRY_DELAY, fuer den kurzen Aussetzer.
# 3. Sind die verbraucht und ist das Netz wirklich weg, kommt der Schlafmodus:
#    alle NET_WAIT_INTERVAL pruefen, ob es wieder da ist, und dann denselben
#    Schritt erneut, mit frischen Versuchen. Nach NET_WAIT_MAX ab dem ersten
#    Einschlafen gibt er auf. Gedacht fuer Bauarbeiten am Verteiler, einen
#    abgeschalteten Switch oder eine Routingstoerung, die sind meist nach
#    einer Stunde vorbei. Anlass war der 11.09.2026: ein nachtlicher Ausfall
#    am Standort unseres Bauhosts beendete den Lauf im golden tree.
#    Ist das Netz dagegen da und der Schritt scheitert trotzdem immer wieder
#    mit einem Netzfehler (Quelle weg, Hash passt nicht), hilft Warten nicht:
#    Aufgabe nach den Versuchen aus 2.
#
# Wiederholen ist fuer alle Aufrufer unschaedlich: git clone raeumt hinter
# sich auf, make update und make download setzen neu auf, und make baut ohnehin
# nur, was noch fehlt - der Bauschritt macht dort weiter, wo er stand.
#
# Rueckgabe: 0 oder der Exitcode des letzten Versuchs.
net_retry ()
{
  local DESC="$1" CMD="$2" LOG="${3:-}"
  local CAP="" SEEN GRUND NETZ STATUS_FILE="" STATUS_SAVED=""
  local -i attempt=0 rc=0 OFF=0 SLEEP_SINCE=0 REST SCHLAF

  NET_RETRY_WAITED=0
  if [ -z "$LOG" ]; then
    CAP="$(mktemp)"
  fi

  while :; do
    attempt+=1
    if [ -n "$LOG" ]; then
      OFF="$(stat -c %s -- "$LOG" 2>/dev/null || echo 0)"
    fi

    # ERR-Trap aus und errexit nur fuer den Befehl: ein gescheiterter Versuch
    # soll den Lauf nicht beenden und auch nicht "Abbruch" melden. Nicht als
    # "befehl || rc=$?": in einem ||-Zweig ignoriert bash errexit auch in allen
    # Funktionen darunter, build_site_target liefe nach einem gescheiterten
    # make einfach weiter.
    trap - ERR
    set +e
    if [ -n "$LOG" ]; then
      ( set -e; eval "$CMD" )
    else
      ( set -e; eval "$CMD" ) 2>&1 | tee -- "$CAP"
    fi
    rc=$?
    set -e
    trap on_error ERR

    if (( rc == 0 )); then
      break
    fi

    # Nur der erste Treffer: -m1 begrenzt die Zeilen, -o liefert aber jeden
    # Treffer darin ("fatal: unable to access ...: Could not resolve host").
    if [ -n "$LOG" ]; then
      SEEN="$(tail -c +"$(( OFF + 1 ))" -- "$LOG" 2>/dev/null | grep -m1 -oE "$NET_ERROR_REGEX" | head -n1 || true)"
    else
      SEEN="$(grep -m1 -oE "$NET_ERROR_REGEX" -- "$CAP" | head -n1 || true)"
    fi

    if [ -z "$SEEN" ] && net_ok; then
      net_say "$DESC: gescheitert (Exitcode $rc), kein Netzproblem - keine Wiederholung."
      break
    fi
    GRUND="${SEEN:-$NET_CHECK_HOST nicht erreichbar}"

    if (( attempt < DOWNLOAD_ATTEMPTS )); then
      net_say "$DESC: Netzfehler ($GRUND), Versuch $attempt von $DOWNLOAD_ATTEMPTS - naechster in $DOWNLOAD_RETRY_DELAY s."
      sleep "$DOWNLOAD_RETRY_DELAY"
      NET_RETRY_WAITED=$(( NET_RETRY_WAITED + DOWNLOAD_RETRY_DELAY ))
      continue
    fi

    if net_ok; then
      net_say "$DESC: $attempt Versuche mit Netzfehler ($GRUND), obwohl $NET_CHECK_HOST erreichbar ist - Aufgabe, Warten hilft hier nicht."
      break
    fi

    if (( NET_WAIT_MAX <= 0 )); then
      net_say "$DESC: kein Netz ($GRUND), Schlafmodus abgeschaltet (NET_WAIT_MAX=$NET_WAIT_MAX) - Aufgabe."
      break
    fi
    if (( SLEEP_SINCE == 0 )); then
      SLEEP_SINCE="$(date +%s)"
      net_say "$DESC: kein Netz ($GRUND). Schlafmodus: Pruefung alle $(( NET_WAIT_INTERVAL / 60 )) min, Aufgabe um $(date -d "@$(( SLEEP_SINCE + NET_WAIT_MAX ))" +%H:%M)."
    fi

    # Waehrend des Schlafs "netwait" statt der eigentlichen Phase: der
    # Collector zaehlt diesen Prozess dann nicht als belegt, sonst verzerrte
    # ein stundenlanger Schlaf die Empfehlung fuer den naechsten Lauf.
    STATUS_FILE="${STATUS_DIR:-}/${WORKER_TARGET:-main}"
    STATUS_SAVED=""
    if [ -n "${STATUS_DIR:-}" ] && [ -f "$STATUS_FILE" ]; then
      STATUS_SAVED="$(cat -- "$STATUS_FILE")"
      status_set netwait "$(sed -n 's/^target=//p' <<< "$STATUS_SAVED")" \
                         "$(sed -n 's/^domain=//p' <<< "$STATUS_SAVED")"
    fi

    NETZ=false
    while :; do
      REST=$(( SLEEP_SINCE + NET_WAIT_MAX - $(date +%s) ))
      if (( REST <= 0 )); then
        break
      fi
      SCHLAF=$(( REST < NET_WAIT_INTERVAL ? REST : NET_WAIT_INTERVAL ))
      sleep "$SCHLAF"
      NET_RETRY_WAITED=$(( NET_RETRY_WAITED + SCHLAF ))
      if net_ok; then
        NETZ=true
        break
      fi
      net_say "$DESC: Schlafmodus, noch kein Netz."
    done

    if [ -n "$STATUS_SAVED" ]; then
      printf '%s\n' "$STATUS_SAVED" > "$STATUS_FILE.tmp"
      mv -f -- "$STATUS_FILE.tmp" "$STATUS_FILE"
    fi

    if [ "$NETZ" != true ]; then
      net_say "$DESC: nach $(( NET_WAIT_MAX / 60 )) min Schlafmodus noch immer kein Netz - Aufgabe."
      break
    fi
    net_say "$DESC: Netz wieder da nach $(( ( $(date +%s) - SLEEP_SINCE ) / 60 )) min Schlafmodus - neuer Versuch."
    attempt=0
  done

  if [ -n "$CAP" ]; then
    rm -f -- "$CAP"
  fi
  return "$rc"
}


# Uebersetzt auf einem frischen Gluon-Baum die Host-Werkzeuge vorab, parallel.
#
# Gluons "make config" braucht ein eigenes Lua und baut dafuer beim ersten Mal
# alle Host-Werkzeuge von OpenWrt (openwrt/tools, darunter cmake). config
# laeuft als Teil von "make clean" und "make download", und beide ruft
# build.sh ohne -j auf: am 25.12.2026 dauerte das 29 min auf einem Kern, der
# Bau des Targets danach 32 min.
#
# Gibt es das Lua schon, ist nichts zu tun. Scheitert der Schritt, geht es
# ohne ihn weiter: der naechste make-Aufruf holt den Rest auf einem Kern nach,
# und ein echter Fehler steht dort allein im Log.
build_host_tools ()
{
  local ARGS="$1"
  local HOST_LUA="openwrt/staging_dir/hostpkg/bin/lua"

  if [ -x "$HOST_LUA" ]; then
    return 0
  fi

  local -i JOB_COUNT="$MAKE_J_VAL"
  if (( JOB_COUNT == 0 )); then
    JOB_COUNT=$(( $(getconf _NPROCESSORS_ONLN) * MAKE_J_FACTOR ))
  fi

  local MAKE_CMD
  printf -v MAKE_CMD "make %q -j %s --output-sync=recurse  %s"  "$HOST_LUA"  "$JOB_COUNT"  "$ARGS"

  echo "Baue die Host-Werkzeuge vorab (frischer Gluon-Baum) ..."
  echo "$MAKE_CMD"
  net_retry "Host-Werkzeuge" "$MAKE_CMD" \
    || echo "Warnung: Die Host-Werkzeuge liessen sich nicht parallel bauen, der naechste Schritt holt sie auf einem Kern nach."
}


# Holt vorab alle Quellen, die der Bau braucht, mit Wiederholung.
#
# Warum vorweg: ohne das werden Quellen erst waehrend des Bauens geholt. Ein
# Netzaussetzer in Stunde drei beendet dann den ganzen Lauf, weil "make" mit
# ungleich null zurueckkommt und errexit greift. Vorgezogen trifft derselbe
# Aussetzer einen billigen, beliebig wiederholbaren Schritt am Anfang - und was
# einmal in dl/ liegt, bleibt liegen, ein spaeterer Lauf braucht dafuer kein
# Netz mehr. Besonders fuer die git-basierten Pakete des Feeds: die haben
# keinen PKG_MIRROR_HASH und werden je Architektur frisch von GitHub geklont.
#
# Einmal je Target mit dem ersten Site-Verzeichnis genuegt: die Paketauswahl
# steht in image-customization.lua, und alle Zeilen der sites-Datei nutzen
# dieselbe Vorlage (multidomain), waehlen also dieselben Pakete.
#
# Sollte das einmal nicht mehr stimmen, faellt trotzdem nichts aus: was hier
# fehlt, wird beim Bauen nachgeholt wie bisher. Der Schritt beschleunigt und
# entschaerft, er ist keine Voraussetzung. Wiederholung und Schlafmodus bei
# Netzausfall: net_retry. Das Nachholen im Bauschritt laeuft ebenfalls dort
# hindurch.
download_sources ()
{
  local ARGS="$1"

  if (( DOWNLOAD_ATTEMPTS <= 0 )); then
    echo "Download-Schritt uebersprungen (DOWNLOAD_ATTEMPTS ist $DOWNLOAD_ATTEMPTS)."
    return 0
  fi

  local -i target_index
  local TARGET MAKE_CMD

  for (( target_index=0; target_index < ${#TARGETS[@]}; target_index += 1 )); do

    TARGET="${TARGETS[target_index]}"
    printf -v MAKE_CMD "make download GLUON_TARGET=%q  %s"  "$TARGET"  "$ARGS"

    echo "Lade die Quellen fuer Target $TARGET ..."
    echo "$MAKE_CMD"
    net_retry "make download ($TARGET)" "$MAKE_CMD" \
      || abort "Die Quellen fuer Target $TARGET liessen sich nicht laden."

  done
}


# Bringt den Gluon-Baum in den Stand, gegen den danach jede Domain gebaut wird:
# wahlweise zuruecksetzen, wahlweise fuer alle Targets aufraeumen, die Patches
# anwenden und "make update" ausfuehren.
#
# Das laeuft hoechstens einmal je build.sh-Lauf, vor der ersten Domain (im
# Parallelbetrieb entfaellt es, wenn der golden tree aktuell ist). Der Baum ist
# weder domain- noch targetspezifisch, die folgenden Domains nutzen ihn also
# unveraendert weiter. Die erste Site bekommt er nur, weil "make" ein gueltiges
# GLUON_SITEDIR braucht und weil prepare.sh als Kopie in jedem
# zusammengesetzten Site-Verzeichnis liegt.
prepare_gluon_tree ()
{
  local RELBRANCH="$1"
  local GLUONBRANCH="$2"
  local TEMPLATE_NAME="$3"
  local SITE_CODE="$4"

  local ARGS
  build_make_args "$RELBRANCH" "$TEMPLATE_NAME" "$SITE_CODE"

  local MAKE_CMD
  local TARGET
  local -i target_index

  if [ "$GITRESET" = true ]; then
    echo "Setze den Gluon-Baum auf $(gluon_target_ref "$GLUONBRANCH") zurueck ..."
    rm -rf .git/rebase-apply
    # Hinweis: das stellt nur versionierte Dateien wieder her. Den Gluon-Baum
    # zusaetzlich aufzuraeumen unterbleibt bewusst: "make clean" laeuft fuer
    # Targets, die Gluon schon kennt, vor den post-update-Patches; Dateien, die
    # erst ein Patch anlegt, muessen also aus dem vorigen Lauf ueberleben
    # (Targets, die erst ein Patch registriert, raeumt CLEAN_LATER danach auf,
    # siehe unten). Alle Patches am Gluon-Baum in die
    # pre-update-Phase zu verlegen, wuerde das beheben; bis dahin machte ein
    # Aufraeumen hier "make clean" fuer diese Targets kaputt.
    git reset --hard "$(gluon_target_ref "$GLUONBRANCH")"

    # Hier sind vier Git-Repositories ineinandergeschachtelt: diese
    # Build-Umgebung, der Gluon-Baum, der OpenWrt-Baum darin und die
    # Paket-Feeds daneben. Ein Reset in einem davon erreicht die anderen nicht.
    #
    # Die Module sind *keine* Submodule: "make update" legt sie mit einem
    # schlichten "git init" an (Gluons scripts/update.sh), und Gluons .gitignore
    # verbirgt sie vor dem Baum darueber. Weder Gluon noch OpenWrt 23.05 hat eine
    # .gitmodules-Datei, das "git submodule foreach --recursive", das hier
    # frueher stand, lief also ueber nichts - in beiden Baeumen. Die Modulliste
    # muss stattdessen von Gluon selbst kommen.
    #
    # Der Reset allein genuegt auch nicht: Patches, die Dateien hinzufuegen (die
    # Device Trees der Cudy 3000, der zbit-Kernelpatch), lassen diese liegen, und
    # der Baum ist dann halb gepatcht - neue Dateien noch da, Aenderungen an
    # versionierten Dateien weg. Der naechste Lauf scheitert dann mit "the next
    # patch would create the file ..., which already exists".
    #
    # "git clean -fd" bewusst ohne -x: OpenWrts .gitignore erfasst dl, bin,
    # build_dir, staging_dir, tmp, logs, feeds und package/feeds, also bleiben
    # der Download-Cache und der Baubaum erhalten.
    local MODULE
    local MODULE_LIST
    MODULE_LIST="$(GLUON_SITEDIR="$SANDBOX_DIR/assembled/$TEMPLATE_NAME/$SITE_CODE" \
                   bash -c '. scripts/modules.sh && echo "$GLUON_MODULES"')"

    for MODULE in $MODULE_LIST; do
      if [ ! -d "$MODULE/.git" ]; then
        echo "Modul $MODULE gibt es noch nicht, \"make update\" legt es an."
        continue
      fi
      echo "Setze das Modul $MODULE zurueck ..."
      git -C "$MODULE" reset --hard
      git -C "$MODULE" clean -fd
    done
  fi

  # Die pre-update-Patches legen Dateien unter patches/openwrt und
  # patches/packages im Gluon-Baum ab; "make update" wendet sie gleich danach
  # auf die Module an (Gluons scripts/patch.sh). Spaeter abgelegt, wirkten sie
  # erst im folgenden Lauf.
  echo "Wende die pre-update-Patches aus patches/ an ..."
  "$SANDBOX_DIR/assembled/$TEMPLATE_NAME/$SITE_CODE/prepare.sh" pre-update

  # "make update" holt und patcht die externen Repositories (OpenWrt und die
  # Feeds). Es muss zuerst kommen: jede andere Regel laeuft ueber "config", und
  # das braucht openwrt/staging_dir/hostpkg/bin/lua und bricht sonst ab mit
  # "You don't seem to have obtained the external repositories needed by Gluon;
  # please call `make update` first!". Das gilt auch fuer "make clean".
  # Die Regel haengt weder vom Target noch von der Site ab, einmal je Lauf
  # genuegt also.
  echo "Gluon make update..."
  printf -v MAKE_CMD "make update %s"  "$ARGS"
  echo "$MAKE_CMD"
  net_retry "make update" "$MAKE_CMD" \
    || abort "\"make update\" gescheitert."

  apk_key_install

  # Gluons "make clean" gilt je Target, es muss also fuer jedes einzeln laufen.
  #
  # Targets, die erst ein post-update-Patch registriert (bei uns
  # qualcommax-ipq50xx und -ipq60xx), kennt Gluon an dieser Stelle noch nicht, und "make
  # clean" braeche bei ihnen ab ("make config" listet die bekannten Targets und
  # scheitert). Ob Gluon ein Target kennt, entscheidet "make list-targets",
  # nicht die Datei targets/<target>: der Reset oben stellt targets/targets.mk
  # wieder her, laesst aber die unversionierte Target-Datei des vorigen Laufs
  # liegen; die Datei existiert also, waehrend Gluon das Target noch nicht
  # kennt (15.11.2026). Ihr "make clean" wird auf nach den post-update-Patches
  # verschoben, damit auch fuer sie nichts vom vorigen Lauf liegen bleibt.
  local -a CLEAN_LATER=()
  if [ "$MAKECLEAN" = true ]; then
    local KNOWN_TARGETS
    KNOWN_TARGETS="$(eval "make list-targets $ARGS" 2>/dev/null || true)"
    if [ -z "$KNOWN_TARGETS" ]; then
      echo "Warnung: \"make list-targets\" lieferte nichts, raeume jetzt jedes Target auf."
    fi
    # "make clean" zieht config nach sich, siehe build_host_tools.
    build_host_tools "$ARGS"
    for (( target_index=0; target_index < ${#TARGETS[@]}; target_index += 1 )); do
      TARGET="${TARGETS[target_index]}"
      if [ -n "$KNOWN_TARGETS" ] && ! printf '%s\n' "$KNOWN_TARGETS" | grep -qxF -- "$TARGET"; then
        echo "Verschiebe \"make clean\" fuer Target $TARGET: Gluon kennt es noch nicht (ein post-update-Patch registriert es)."
        CLEAN_LATER+=( "$TARGET" )
        continue
      fi
      echo "Raeume den Gluon-Baum fuer Target $TARGET auf ..."
      printf -v MAKE_CMD  "make clean GLUON_TARGET=%q  %s"  "$TARGET"  "$ARGS"
      echo "$MAKE_CMD"
      eval "$MAKE_CMD"
    done
  fi

  # Die post-update-Patches muessen zuletzt laufen: einige davon patchen
  # openwrt/ (siehe add-cudy-3000.sh), und "make update" ueberschreibt lokale
  # Aenderungen in den externen Repositories.
  echo "Wende die post-update-Patches aus patches/ an ..."
  "$SANDBOX_DIR/assembled/$TEMPLATE_NAME/$SITE_CODE/prepare.sh" post-update

  # Die verschobenen "make clean". Ein Target, das hier noch unbekannt ist,
  # meldet check_targets_known gleich darunter; es wird uebersprungen, damit
  # die Meldung dort und nicht ein scheiterndes "make config" den Abbruch
  # erklaert.
  if (( ${#CLEAN_LATER[@]} > 0 )); then
    local KNOWN_NOW
    KNOWN_NOW="$(eval "make list-targets $ARGS" 2>/dev/null || true)"
    for TARGET in "${CLEAN_LATER[@]}"; do
      printf '%s\n' "$KNOWN_NOW" | grep -qxF -- "$TARGET" || continue
      echo "Raeume den Gluon-Baum fuer Target $TARGET auf (verschoben) ..."
      printf -v MAKE_CMD  "make clean GLUON_TARGET=%q  %s"  "$TARGET"  "$ARGS"
      echo "$MAKE_CMD"
      eval "$MAKE_CMD"
    done
  fi

  check_targets_known "$ARGS"

  # Ohne MAKECLEAN braucht erst der Download das Lua, bei GOLDEN_COMPILE=false
  # sogar jeder Worker fuer sich. Sonst ist es hier schon da.
  build_host_tools "$ARGS"

  # Erst jetzt, denn die post-update-Patches aendern Paketdefinitionen im
  # OpenWrt-Baum - vorher gezogen waeren es teils die falschen Quellen.
  #
  # Baum je Target (GOLDEN_COMPILE=false): nicht hier, sondern je Worker zu
  # Beginn seines Targets, siehe worker_download. Hier liefen die Targets
  # nacheinander auf einem Kern: 26111822bro 24 x 1:40 min = 40 min, fast
  # ohne Netz - die Zeit geht in config und den Paketscan, nicht ins Laden.
  if [ "${DOWNLOAD_IN_WORKER:-false}" = true ]; then
    echo "Download der Quellen: je Worker zu Beginn seines Targets (GOLDEN_COMPILE=false)."
  else
    download_sources "$ARGS"
  fi
}

# Baut ein Target einer Domain. Das ist die Arbeitseinheit, die die beiden
# Schleifenreihenfolgen (siehe BUILD_ORDER) verschieden anordnen.
build_site_target ()
{
  local RELBRANCH="$1"
  local TEMPLATE_NAME="$2"
  local SITE_CODE="$3"
  local TARGET="$4"

  local ARGS
  build_make_args "$RELBRANCH" "$TEMPLATE_NAME" "$SITE_CODE"

  # MAKE_J_VAL ist in der Konfiguration 0, wenn sich die Job-Zahl aus der Zahl
  # der CPU-Kerne ergeben soll.
  local JOB_COUNT="$MAKE_J_VAL"

  if (( JOB_COUNT == 0 )); then
    JOB_COUNT="$(( $(getconf _NPROCESSORS_ONLN) * MAKE_J_FACTOR ))"
    # Im Parallelbetrieb teilen sich die Worker die Maschine. Mit dem vollen
    # Wert je Worker stritten sich in den Kompilierschueben bis zu Worker x
    # Kerne x Faktor Jobs um die Kerne (unser Bauhost: 6 x 72 = 432 auf 36,
    # vmstat r bis 95). Der golden tree im Hauptprozess behaelt den vollen
    # Wert, er baut allein. Ein ausdrueckliches MAKE_J_VAL gilt unveraendert.
    if [ -n "$WORKER_TARGET" ] && (( ${PAR_WORKERS:-1} > 1 )); then
      JOB_COUNT=$(( JOB_COUNT / PAR_WORKERS ))
      (( JOB_COUNT >= 2 )) || JOB_COUNT=2
    fi
  fi

  local MAKE_CMD="" KEEP=""

  # Weitere Site desselben Targets (key nach nokey): Gluons clean_output.lua
  # soll die Paketausgabe bin/targets/<board>/<sub>/packages stehen lassen,
  # sonst packt OpenWrt alle kmods neu (26112222bro ath79: 19 von 39 min).
  # Nur wenn die erste Site dieses Targets in diesem Lauf schon gebaut ist;
  # der erste Bau raeumt wie bisher auf, damit nichts Altes in den Feed
  # geraet. Wirkt nur mit FirmwareConfigs-Patch
  # patches/build/gluon-clean-output-keep-packages.patch, sonst ignoriert
  # Gluon die Variable.
  if [ "$TEMPLATE_NAME/$SITE_CODE" != "${ALL_SITE_TEMPLATE_NAMES[0]}/${ALL_SITE_CODES[0]}" ] &&
     state_has build "${ALL_SITE_TEMPLATE_NAMES[0]}" "${ALL_SITE_CODES[0]}" "$TARGET"; then
    KEEP=1
  fi

  echo "GLUONDEVICEs $GLUONDEVICES"
  echo "Baue die Firmware fuer site_code $SITE_CODE, Target $TARGET ..."
  if [ -n "$KEEP" ]; then
    echo "Behalte die Paketausgabe der ersten Site (NF_KEEP_TARGET_PACKAGES=1)."
    MAKE_CMD="NF_KEEP_TARGET_PACKAGES=1 "
  fi
  printf -v MAKE_CMD "%smake GLUON_TARGET=%q"  "$MAKE_CMD"  "$TARGET"
  # V=s heisst fuer das Gluon-Buildsystem: volles Buildlog (Build-Befehle, Compiler-Warnungen usw. anzeigen).
  if [ "$VERBOSE_BUILD" = true ]; then
    MAKE_CMD+=" V=s"
  fi
  MAKE_CMD+=" $ARGS"
  MAKE_CMD+=" -j $JOB_COUNT  --output-sync=recurse"
  if [ ! -z "$GLUONDEVICES" ] && [ "${#GLUONDEVICES}" -gt 1 ]; then
    # Gequotet wie jedes andere Argument auch: MAKE_CMD laeuft durch eval, und
    # unquotet zerfaellt eine Liste mit mehr als einem Geraet in Woerter. Das
    # zweite und jedes weitere wurde dann als make-Ziel gelesen -
    # "No rule to make target 'ubiquiti-edgerouter-x-sfp-ka'". Mit einem
    # einzelnen Geraet fiel es nicht auf.
    append_quoted_arg  MAKE_CMD  GLUON_DEVICES  "$GLUONDEVICES"
    echo "fuer GLUONDEVICEs $GLUONDEVICES"
  fi
  echo "$MAKE_CMD"
  eval "$MAKE_CMD"

  collect_opkg_feeds "$TARGET"
  check_overlay_headroom "$TARGET" "$TEMPLATE_NAME" "$SITE_CODE"
  record_device_list "$TARGET" "$TEMPLATE_NAME" "$SITE_CODE"
  report_rootfs_size "$TARGET" "$TEMPLATE_NAME" "$SITE_CODE"
  report_openwrt_config "$TARGET" "$TEMPLATE_NAME" "$SITE_CODE"
  report_kernel_versions "$TARGET" "$TEMPLATE_NAME" "$SITE_CODE"
}

# Kernel- und WLAN-Treiberversionen aus den OpenWrt-Manifesten dieses
# Bauschritts, fuer build-info.txt (write_build_info). Gleich nach dem Bau,
# weil bin/targets im Parallelbetrieb im Overlay des Workers liegt und mit ihm
# verworfen wird. write_build_info suchte bis 22.12.2026 selbst im golden
# tree; mit GOLDEN_COMPILE=false steht dort nichts, und der Abschnitt fehlte.
#
# Nur das Verzeichnis dieses Targets: unter bin/targets liegen auch Targets
# aus frueheren Laeufen (Testlauf 26092701bro: 5.15.198 neben 5.15.211). Der
# Gluon-Target-Name ist <board>-<subtarget>, das Manifest liegt unter
# bin/targets/<board>/<subtarget>.
#
# Ablage: images/running/buildinfo/kernel-<template>-<site>-<target>.txt, bleibt
# bei --resume also erhalten. Nur Dokumentation, der Bau laeuft weiter.
report_kernel_versions ()
{
  local TARGET="$1" TEMPLATE_NAME="$2" SITE_CODE="$3"
  local OUT="$SANDBOX_DIR/images/running/buildinfo/kernel-$TEMPLATE_NAME-$SITE_CODE-$TARGET.txt"
  local BIN="$GLUON_DIR/openwrt/bin/targets/${TARGET%%-*}/${TARGET#*-}"
  local LINES

  mkdir -p "$(dirname "$OUT")"
  LINES="$(find "$BIN" -maxdepth 1 -name '*.manifest' -exec \
           grep -hE '^(kernel|kmod-mac80211|kmod-mt7915e|kmod-ath10k|kmod-ath9k) ' {} + 2>/dev/null | sort -u || true)"
  if [ -z "$LINES" ]; then
    rm -f -- "$OUT"
    echo "  Kernelversion $TARGET: kein OpenWrt-Manifest mit Kernel unter bin/targets - uebersprungen."
    return 0
  fi
  printf '%s\n' "$LINES" > "$OUT"
  echo "  Kernelversion $TARGET: $(sed -n 's/^kernel - //p' "$OUT" | tr '\n' ' ')- $(basename "$OUT")"
}

# openwrt/.config des Bauschritts sichern und gegen die erste Site desselben
# Targets vergleichen.
#
# Anlass: Der key-Bau packte in 26112222bro socat, linux-firmware,
# neanderfunk-ddhcpd und neanderfunk-node-whisperer neu aus, als haette sich
# ihre Konfiguration geaendert. Erwartet ist, dass sich die .config der
# beiden Sites nur in CONFIG_GLUON_SITEDIR und CONFIG_GLUON_SITE_VERSION
# unterscheidet. Ob das stimmt, zeigt der Vergleich.
#
# Ablage unter images/running/buildinfo/: config-<template>-<site>-<target>.txt
# und fuer jede weitere Site config-diff-<template>-<site>-<target>.txt
# (diff -u gegen die erste Site). Nur Diagnose, der Bau laeuft weiter.
report_openwrt_config ()
{
  local TARGET="$1" TEMPLATE_NAME="$2" SITE_CODE="$3"
  local DIR="$SANDBOX_DIR/images/running/buildinfo"
  local CONF="$SANDBOX_DIR/gluon/openwrt/.config"
  local OUT="$DIR/config-$TEMPLATE_NAME-$SITE_CODE-$TARGET.txt"
  local FIRST="$DIR/config-${ALL_SITE_TEMPLATE_NAMES[0]}-${ALL_SITE_CODES[0]}-$TARGET.txt"
  local DIFF="$DIR/config-diff-$TEMPLATE_NAME-$SITE_CODE-$TARGET.txt"

  mkdir -p "$DIR"
  if [ ! -f "$CONF" ]; then
    echo "  .config-Sicherung $TARGET: openwrt/.config fehlt - uebersprungen."
    return 0
  fi
  cp -- "$CONF" "$OUT" || { echo "  .config-Sicherung $TARGET: cp fehlgeschlagen - uebersprungen."; return 0; }

  if [ "$OUT" = "$FIRST" ] || [ ! -f "$FIRST" ]; then
    echo "  .config-Sicherung $TARGET: $(basename "$OUT")"
    return 0
  fi
  local -i RC=0 N
  diff -u -- "$FIRST" "$OUT" > "$DIFF" || RC=$?
  if (( RC > 1 )); then
    echo "  .config-Vergleich $TARGET: diff fehlgeschlagen - uebersprungen."
    return 0
  fi
  N="$(grep -c '^[-+]CONFIG\|^[-+]# CONFIG' "$DIFF" || true)"
  local ANDERE
  ANDERE="$(grep '^[-+]CONFIG\|^[-+]# CONFIG' "$DIFF" | grep -cv 'CONFIG_GLUON_SITE\(DIR\|_VERSION\)=' || true)"
  echo "  .config-Vergleich $TARGET gegen ${ALL_SITE_CODES[0]}: $N geaenderte Zeilen, davon $ANDERE ausser Site-Pfad und -Version - $(basename "$DIFF")"
}

# Wie gross ist das Ausgangs-Rootfs, das OpenWrt fuer jeden Geraete-Rootfs
# kopiert (include/image.mk, target-dir-%: cp -fpR root.orig-<board>)?
#
# Anlass: mediatek-filogic schrieb in 26112222bro je Site rund 173 GB allein
# mit cp, 30 Kopien von root.orig-mediatek, also gut 5 GB je Kopie; ath79
# mit ebenso vielen Paketen keine 0.5 GB. Woran das liegt, zeigen die Logs
# nicht. Nur Diagnose, der Bau laeuft weiter: Groesse der Wurzeln, Zahl und
# Summe der target-dir-*, die 25 groessten Dateien in root.orig-*. Ergebnis
# im Log und unter images/running/buildinfo/rootfs-<template>-<site>-<target>.txt.
report_rootfs_size ()
{
  local TARGET="$1" TEMPLATE_NAME="$2" SITE_CODE="$3"
  local OUT="$SANDBOX_DIR/images/running/buildinfo/rootfs-$TEMPLATE_NAME-$SITE_CODE-$TARGET.txt"
  local BD="$SANDBOX_DIR/gluon/openwrt/build_dir"

  mkdir -p "$(dirname "$OUT")"
  {
    echo "# Rootfs-Groessen nach dem Bau, KB (du -sk)"
    find "$BD" -maxdepth 1 -name 'target-*' -type d -exec find {} -maxdepth 1 \( -name 'root.orig-*' -o -name 'root-*' \) -type d \; 2>/dev/null |
      while read -r D; do du -sk "$D" 2>/dev/null; done
    local -i N=0 KB=0 K
    local D
    while read -r D; do
      K="$(du -sk "$D" 2>/dev/null | cut -f1)" || K=0
      N+=1; KB+=K
    done < <(find "$BD" -mindepth 3 -maxdepth 3 -name 'target-dir-*' -type d 2>/dev/null)
    echo "target-dir-*: $N Verzeichnisse, zusammen $KB KB"
    echo "# Groesste Dateien in root.orig-* (Bytes)"
    find "$BD" -mindepth 2 -maxdepth 2 -name 'root.orig-*' -type d -exec find {} -type f -printf '%s %P\n' \; 2>/dev/null |
      sort -rn | sed -n 1,25p
  } > "$OUT" 2>&1 || true
  echo "  Rootfs-Groessen $TARGET: $(sed -n 2p "$OUT" 2>/dev/null) - Einzelheiten in $(basename "$OUT")"
}

# Wie viel beschreibbarer Flash (jffs2-Overlay) bleibt auf den NOR-Geraeten?
#
# Auf Geraeten mit squashfs + jffs2 ist das Overlay der Rest der
# Firmware-Partition hinter Kernel und squashfs. Davon haelt jffs2 fuer
# Schreibzugriffe eine Reserve (Kernel 6.6 jffs2_calc_trigger_levels: 2 Bloecke
# plus 2 % der Groesse, bei 64-KB-Bloecken und kleinem Overlay 3 Bloecke =
# 192 KB), df zaehlt sie als belegt. Gluon belegt nach dem Einrichten rund
# 96 KB. Ist das Overlay zu klein, scheitert schon das erste "uci commit".
# Bemerkt wurde das beim Umstieg auf Gluon 2025.1: Archer C6 v2 256 KB,
# UniFi AP 192 KB (30.09.2026).
#
# Grundlage:
#   OpenWrts bin/targets/<target>/<sub>/profiles.json: je Profil die
#     Boardnamen (supported_devices) und, mit Gluons Patch "build: include
#     size-limits to device-metadata", file_size_limits.image = Groesse der
#     Firmware-Partition
#   Gluons fertige Sysupgrade-Images in images/running/<tmpl>/<site>/sysupgrade/
#     (die OpenWrt-Images loescht Gluons copy_output.lua nach dem Kopieren):
#     Boardnamen im Metadaten-Anhang, jffs2-Startmarke 0xdeadc0de; ab dem
#     naechsten Loeschblock (64 KB) beginnt das Overlay
# Zuordnung Image -> Grenze ueber den Boardnamen. Overlay = Grenze - Marke
# (aufgerundet). NAND-Geraete (UBI, tar-Images) haben keine Marke und bleiben
# aussen vor, ebenso Geraete ohne Groessengrenze.
#
# Nur Warnung, der Bau laeuft weiter. Die Tabelle landet im Log und unter
# images/running/buildinfo/overlay-<template>-<site>-<target>.txt.
check_overlay_headroom ()
{
  local TARGET="$1" TEMPLATE_NAME="$2" SITE_CODE="$3"
  (( OVERLAY_WARN_KB > 0 )) || return 0

  local PROFILES="$SANDBOX_DIR/gluon/openwrt/bin/targets/${TARGET/-//}/profiles.json"
  local IMGDIR="$SANDBOX_DIR/images/running/$TEMPLATE_NAME/$SITE_CODE/sysupgrade"
  local OUT="$SANDBOX_DIR/images/running/buildinfo/overlay-$TEMPLATE_NAME-$SITE_CODE-$TARGET.txt"

  if [ ! -f "$PROFILES" ] || [ ! -d "$IMGDIR" ]; then
    echo "  Overlay-Pruefung: profiles.json oder sysupgrade/ fehlt - uebersprungen."
    return 0
  fi
  mkdir -p "$(dirname "$OUT")"

  python3 - "$PROFILES" "$IMGDIR" "$OVERLAY_WARN_KB" > "$OUT" <<'PYEOF' || { echo "  Overlay-Pruefung: fehlgeschlagen, uebersprungen."; return 0; }
import json, os, re, sys
profiles, imgdir, warn_kb = sys.argv[1], sys.argv[2], int(sys.argv[3])
ERASE = 0x10000
MARK = b'\xde\xad\xc0\xde'
# Grenze je Boardname aus OpenWrts profiles.json (nur Geraete mit Grenze)
limit = {}
for pid, p in json.load(open(profiles)).get('profiles', {}).items():
    lim = (p.get('file_size_limits') or {}).get('image')
    if lim:
        for board in p.get('supported_devices', []):
            limit[board] = lim
rows = []
for name in sorted(os.listdir(imgdir)):
    path = os.path.join(imgdir, name)
    if not name.endswith('-sysupgrade.bin') or os.path.islink(path):
        continue
    data = open(path, 'rb').read()
    boards = []
    for m in re.findall(rb'"supported_devices"\s*:\s*\[([^\]]*)\]', data[-16384:]):
        boards += [b.decode() for b in re.findall(rb'"([^"]+)"', m)]
    lim = next((limit[b] for b in boards if b in limit), None)
    if not lim:
        continue
    pos, off = -1, 0
    while True:
        off = data.find(MARK, off)
        if off < 0:
            break
        if off % 0x1000 == 0:
            pos = off
            break
        off += 1
    if pos < 0:
        continue
    start = -(-pos // ERASE) * ERASE
    dev = re.sub(r'^gluon-.*?-\d{8}[a-z]+-|-sysupgrade\.bin$', '', name)
    rows.append(((lim - start) // 1024, dev))
rows.sort()
for kb, dev in rows:
    flag = 'WARNUNG' if kb < warn_kb else 'ok'
    print(f'{flag:8s} {kb:6d} KB Overlay  {dev}')
PYEOF

  local N_WARN
  N_WARN="$(grep -c '^WARNUNG' "$OUT" || true)"
  echo "  Overlay-Pruefung $TARGET: $(grep -c . "$OUT" || true) NOR-Geraete, $N_WARN unter $OVERLAY_WARN_KB KB (Grenze OVERLAY_WARN_KB)."
  grep '^WARNUNG' "$OUT" | sed 's/^/  /' || true
}

# Geraeteliste fuer Menschen, zum Verlinken in den Release Notes (adorfer
# 26.12.2026): Modell, Hinweis, Target. Gleich nach dem Bau jedes Targets,
# weil OpenWrts tmp/.targetinfo (lesbare Namen) im Parallelbetrieb im Overlay
# des Workers liegt. write_device_list fasst am Ende der Domain zusammen.
# Nur Beiwerk: Ein Fehler hier haelt den Bau nicht auf.
device_list_part ()
{
  printf '%s' "$SANDBOX_DIR/images/running/buildinfo/geraete-$1-$2-$3.json"
}

record_device_list ()
{
  local TARGET="$1" TEMPLATE_NAME="$2" SITE_CODE="$3"
  local OUT
  OUT="$(device_list_part "$TEMPLATE_NAME" "$SITE_CODE" "$TARGET")"

  mkdir -p "$(dirname "$OUT")"
  "$BUILDSYS_DIR/scripts/geraeteliste.py" erfassen \
    --gluon "$SANDBOX_DIR/gluon" --target "$TARGET" \
    --images "$SANDBOX_DIR/images/running/$TEMPLATE_NAME/$SITE_CODE" \
    --version "$SBRANCH" --lua "$SANDBOX_DIR/gluon/openwrt/staging_dir/hostpkg/bin/lua" \
    --aus "$OUT" \
    || { echo "  Geraeteliste $TARGET: fehlgeschlagen, uebersprungen."; rm -f -- "$OUT"; }
  return 0
}

# Schreibt site/geraete-<version>.md. Fehlt ein Target, gibt es keine Liste:
# eine lueckenhafte saehe aus wie eine vollstaendige.
write_device_list ()
{
  local SITE_IMAGE_DIR="$1" RELBRANCH="$2" TEMPLATE_NAME="$3" SITE_CODE="$4"
  local T P
  local -a PARTS=()

  for T in "${BUILD_TARGETS[@]}"; do
    P="$(device_list_part "$TEMPLATE_NAME" "$SITE_CODE" "$T")"
    if [ ! -s "$P" ]; then
      echo "Geraeteliste: Angaben zu $T fehlen, keine Liste geschrieben."
      return 0
    fi
    PARTS+=( "$P" )
  done
  "$BUILDSYS_DIR/scripts/geraeteliste.py" liste \
    --manifest "$SANDBOX_DIR/images/running/$TEMPLATE_NAME/$SITE_CODE/sysupgrade/$RELBRANCH.manifest" \
    --version "$SBRANCH" --kopf "$SANDBOX_DIR/docs/geraeteliste-kopf.md" \
    --aus "$SITE_IMAGE_DIR/geraete-$SBRANCH.md" "${PARTS[@]}" \
    || echo "Geraeteliste: fehlgeschlagen, uebersprungen."
  return 0
}

# Sammelt die Paketfeeds aus bin/packages/<arch>/ ein: opkg (Packages.gz) oder
# ab OpenWrt 25.12 apk (packages.adb). Das Verzeichnis heisst in beiden Faellen
# opkg-<gluon>: signup, Firmwareserver und site.conf kennen es unter dem Namen.
#
# Gluons scripts/copy_output.lua nimmt allein bin/targets/<target>/packages mit,
# also den Target-Baum mit den Kernelmodulen, und das auch nur bei einem Lauf
# ohne GLUON_DEVICES (dortige Zeile 94). Die Feeds mit den uebrigen Paketen
# bleiben liegen:
#
#   gluon, gluon_base   Gluons eigene Pakete
#   community           freifunk-gluon/community-packages
#   neanderfunk         unser eigener Feed
#   base, packages, ... was OpenWrt fuer diesen Bau uebersetzt hat
#
# Damit war bisher keines unserer Pakete auf einem Knoten nachinstallierbar.
#
# Je Target, nicht einmal am Ende: bei MAKECLEAN=true reicht "make clean" an
# OpenWrt durch und raeumt bin/ vollstaendig weg, der naechste Target-Bau faende
# sonst nichts mehr vor.
#
# Ziel ist nach Target geschluesselt, nicht nach Architektur - genau wie der
# schon veroeffentlichte modules-Feed (/firmware/modules/gluon-<release>/<target>).
# Nach Architektur waere kuerzer, aber ath79-generic, -nand und -mikrotik teilen
# sich mips_24kc: die drei Laeufe erzeugen je einen eigenen Packages-Index ueber
# ihre je eigene Paketauswahl, und beim Zusammenkopieren gaebe der letzte den
# Ton an. Die ipk-Dateien der anderen blieben liegen, waeren aber nicht mehr
# indiziert. Ein Neuerzeugen des Index scheidet aus: die Knoten pruefen
# Signaturen (opkg: option check_signature in /etc/opkg.conf, Packages.sig;
# apk: immer, die Signatur steckt in packages.adb), und die traegt unseren
# Bau-Schluessel. Also lieber ein paar Megabyte doppelt.
collect_opkg_feeds ()
{
  local TARGET="$1"

  local SRC="$SANDBOX_DIR/gluon/openwrt/bin/packages"
  # "ramips-mt7621" -> "ramips/mt7621", das ist Gluons bindir und zugleich %S
  # in den opkg-URLs der site.conf.
  local BINDIR="${TARGET/-//}"

  # Nach Gluon-Zweig getrennt: "v2025.1.x" -> "opkg-2025.1.x". Abgeschnitten
  # wird allein das fuehrende "v", sonst steht dort woertlich, was in Feld 2 der
  # sites-Datei steht - der Pfad laesst sich also dagegen grepen, und es gibt
  # keine Umformung, die spaeter auseinanderlaufen koennte.
  #
  # Ein Lauf hat immer genau einen Gluon-Baum, deshalb genuegt der erste
  # Eintrag - build.sh nimmt ihn an anderer Stelle schon fuer
  # "git reset --hard origin/$GLUONBRANCH".
  #
  # Warum ueberhaupt getrennt: die Verzeichnisse tragen zwar den Release im
  # Namen und kollidieren nicht, aber so laesst sich die Aufbewahrung je Zweig
  # steuern. Ein Knoten, der noch auf dem alten Zweig steht, verliert sein
  # Verzeichnis dann nicht, wenn beim anderen aufgeraeumt wird - und das gilt
  # in beide Richtungen, ob nun vorab oder nachtraeglich ausgerollt wird.
  local GLUON_BRANCH_LABEL="${ALL_SITE_GLUON_BRANCHES[0]-}"
  GLUON_BRANCH_LABEL="${GLUON_BRANCH_LABEL#v}"
  if [ -z "$GLUON_BRANCH_LABEL" ]; then
    abort "collect_opkg_feeds: der Gluon-Zweig steht nicht fest, Feld 2 der sites-Datei ist leer."
  fi

  local DEST="$SANDBOX_DIR/images/running/opkg-$GLUON_BRANCH_LABEL/gluon-$SBRANCH/$BINDIR"

  local arch_dir feed

  if [ ! -d "$SRC" ]; then
    echo "  bin/packages fehlt - keine Paketfeeds einzusammeln."
    return 0
  fi

  for arch_dir in "$SRC"/*/; do
    [ -d "$arch_dir" ] || continue

    for feed in "$arch_dir"*/; do
      [ -d "$feed" ] || continue
      # Ohne Index ist das Verzeichnis fuer opkg und apk wertlos.
      [ -f "$feed/Packages.gz" ] || [ -f "$feed/packages.adb" ] || continue

      mkdir -p "$DEST"
      cp -r "$feed" "$DEST/" \
        || abort "Paketfeed $feed liess sich nicht nach $DEST kopieren."
    done
  done

  if [ -d "$DEST" ]; then
    echo "  Paketfeeds nach images/running/opkg-$GLUON_BRANCH_LABEL/gluon-$SBRANCH/$BINDIR: $(ls "$DEST" | tr '\n' ' ')"
  fi
}

# Laeuft einmal je Domain, wenn alle ihre Targets gebaut sind: Manifest,
# Signatur und die Kopie der Site-Konfiguration neben den Images.
finalize_site ()
{
  local RELBRANCH="$1"
  local TEMPLATE_NAME="$2"
  local SITE_CODE="$3"

  local ARGS
  build_make_args "$RELBRANCH" "$TEMPLATE_NAME" "$SITE_CODE"

  # Parameter fuer die Buildbot-Signatur
  local SIGN_ARGS=""
  SIGN_ARGS+=" $(cat "$SANDBOX_DIR/buildkeys/$SIGNKEY_FILE")"
  SIGN_ARGS+=" $SANDBOX_DIR/images/running/$TEMPLATE_NAME/$SITE_CODE/sysupgrade/$RELBRANCH.manifest"

  local MAKE_CMD
  local SIGN_CMD

  echo "Erzeuge das Manifest..."

  printf -v MAKE_CMD "make manifest %s"  "$ARGS"
  echo "$MAKE_CMD"
  eval "$MAKE_CMD"

  printf -v SIGN_CMD "$BUILDSYS_DIR/esign $SIGN_ARGS"
  echo "$SIGN_CMD"
  eval "$SIGN_CMD"

  local SITE_IMAGE_DIR="$SANDBOX_DIR/images/running/$TEMPLATE_NAME/$SITE_CODE/site"

  echo "Kopiere das Build-Ergebnis nach \"$SITE_IMAGE_DIR\" ..."
  # Das Verzeichnis kann von einem frueheren Lauf schon existieren.
  mkdir --parents -- "$SITE_IMAGE_DIR"

  local -a RSYNC_EXCLUDE_ARGS=()
  local PATTERN

  for PATTERN in "${SITE_COPY_EXCLUDES[@]}"; do
    RSYNC_EXCLUDE_ARGS+=( --exclude "$PATTERN" )
  done

  # Ohne die Logs: das von finalize wird gerade noch geschrieben, und
  # build.log.gz setzt run_finalize_step erst danach zusammen.
  RSYNC_EXCLUDE_ARGS+=( --exclude '/build.log' --exclude '/build-*.log' )

  rsync --archive "$SANDBOX_DIR/assembled/$TEMPLATE_NAME/$SITE_CODE/" "${RSYNC_EXCLUDE_ARGS[@]}" "$SITE_IMAGE_DIR"

  # Das Buildskript und alle drei Konfigurationen neben die Images legen, damit
  # sichtbar bleibt, mit welchen Einstellungen sie gebaut wurden.
  cp -- "$BUILD_SH" "$SITE_IMAGE_DIR/"
  cp -- "$BUILD_CONF_FILE" "$TARGETS_CONF_FILE" "$DOMAINS_CONF_FILE" "$SITE_IMAGE_DIR/"

  # Das Patch-Protokoll liegt eine Ebene ueber dem Site-Verzeichnis und wuerde
  # vom rsync nicht erfasst. Es ist klein und zeigt, welche Patches beim
  # Vorbereiten des Baums angewendet wurden.
  if [ -f "$SANDBOX_DIR/assembled/prepare.log" ]; then
    cp -- "$SANDBOX_DIR/assembled/prepare.log" "$SITE_IMAGE_DIR/"
  fi

  write_build_info "$SITE_IMAGE_DIR" "$RELBRANCH" "$TEMPLATE_NAME" "$SITE_CODE"
  write_device_list "$SITE_IMAGE_DIR" "$RELBRANCH" "$TEMPLATE_NAME" "$SITE_CODE"
}


# Rueckfallebene am Ende des Laufs: packt ein ungepacktes site/build.log, falls
# noch eines herumliegt. Im Normalfall gibt es keines mehr - die Logs werden
# gepackt, sobald ihr Schritt durch ist (store_target_log, finish_site_log).
# Uebrig bleiben kann eines nur aus einem Lauf, den ein aelteres build.sh
# begonnen hat und dieses mit --resume fortsetzt.
#
# Mit V=s sind das je Domain mehrere Dutzend MB, die sich um etwa Faktor 25
# packen lassen. gzip statt xz, weil zgrep, zcat und zless ueberall da sind -
# xz kaeme auf zwei Drittel der Groesse, aber mit xzgrep.
compress_build_logs ()
{
  local -i site_index
  local -i GEPACKT=0
  local LOG

  for (( site_index=0; site_index < ${#ALL_SITE_RELBRANCHES[@]}; site_index += 1 )); do
    LOG="$SANDBOX_DIR/images/running/${ALL_SITE_TEMPLATE_NAMES[$site_index]}/${ALL_SITE_CODES[$site_index]}/site/build.log"
    if [ -f "$LOG" ]; then
      gzip --force --best -- "$LOG"
      GEPACKT=$(( GEPACKT + 1 ))
    fi
  done

  (( GEPACKT == 0 )) || echo "$GEPACKT liegengebliebene(s) Build-Log(s) gepackt."
}

# Haengt einen Datensatz an die Zeiten-CSV an. Die Datei ist dafuer gedacht,
# Build-Laeufe miteinander zu vergleichen, etwa die beiden BUILD_ORDER-Varianten.
log_build_time ()
{
  local PHASE="$1"
  local TEMPLATE_NAME="$2"
  local SITE_CODE="$3"
  local TARGET="$4"
  local ELAPSED_SECONDS="$5"
  local NOTE="${6:-}"

  # Lauf-ID und Build-Reihenfolge muessen mit hinein, weil die Datei ueber
  # Laeufe hinweg fortgeschrieben wird; ohne sie liessen sich die Zeilen zweier
  # Laeufe nicht auseinanderhalten. Der Template-Name ist noetig, weil key- und
  # nokeys-Variante einer Domain denselben site_code tragen und sich nur im
  # Template unterscheiden.
  printf '%s,%s,%s,%s,%s,%s,%s,%s,%s,%s\n' \
         "$BUILD_RUN_ID" \
         "$(date --iso-8601=seconds)" \
         "$(date +%s)" \
         "$BUILD_ORDER" \
         "$PHASE" \
         "$TEMPLATE_NAME" \
         "$SITE_CODE" \
         "$TARGET" \
         "$ELAPSED_SECONDS" \
         "$NOTE" \
         >>"$BUILD_TIMES_FILE"
}

# Schreibt den abschliessenden run_end-Datensatz samt Exitstatus. Von
# open_build_times_file als EXIT-Trap eingehaengt, damit auch ein abgebrochener
# oder gescheiterter Lauf einen Schlussdatensatz hinterlaesst: ein Lauf, dessen
# Zeilen kein run_end abschliesst, ist unvollstaendig und darf nicht als
# fertige Messung gelesen werden.
finish_build_times_file ()
{
  local -i EXIT_STATUS="$?"

  # Nicht in einer Subshell ausloesen, etwa auf der linken Seite einer Pipe.
  if [ "$BASHPID" != "$$" ]; then
    return
  fi

  # Laufende Worker nicht verwaisen lassen. Bricht der Hauptprozess ab - durch
  # Strg-C, kill oder einen Fehler -, liefen sie sonst weiter: Kindprozesse
  # beendet niemand, ihre Ergebnisse saemmelte keiner ein, und ein --resume
  # startete neue Worker in dieselben Overlay-Verzeichnisse, in denen die alten
  # noch schreiben.
  #
  # Nicht zu verwechseln mit einem gescheiterten Worker: den regelt
  # run_parallel, indem es die uebrigen zu Ende bringt. Dann ist
  # WORKER_LAUFEND hier schon leer.
  #
  # TERM an die ganze Gruppe, hoechstens 10 Sekunden warten - sofort weiter,
  # sobald alles weg ist -, dann KILL fuer den Rest.
  if (( ${#WORKER_LAUFEND[@]} > 0 )); then
    echo "Beende ${#WORKER_LAUFEND[@]} noch laufende(n) Worker: ${WORKER_LAUFEND[*]}" >&2
    local PID
    local -i FRIST=0 LEBT
    for PID in "${!WORKER_LAUFEND[@]}"; do
      kill -TERM -- "-$PID" 2>/dev/null || true
    done
    while (( FRIST < 10 )); do
      LEBT=0
      for PID in "${!WORKER_LAUFEND[@]}"; do
        kill -0 -- "-$PID" 2>/dev/null && LEBT=1
      done
      (( LEBT )) || break
      sleep 1
      FRIST+=1
    done
    for PID in "${!WORKER_LAUFEND[@]}"; do
      kill -KILL -- "-$PID" 2>/dev/null || true
    done
    wait "${!WORKER_LAUFEND[@]}" 2>/dev/null || true
    WORKER_LAUFEND=()
  fi

  # Am normalen Ende ist der Collector schon gestoppt und seine Empfehlung
  # uebernommen, dann tut das hier nichts. Bei einem Abbruch wertet er noch aus,
  # seine Empfehlung bleibt aber nur in der Datei dieses Laufs - ein
  # abgebrochener Lauf setzt die gueltige Empfehlung nicht.
  collector_stop

  local UPTIME
  read_uptime_as_integer

  log_build_time run_end "-" "-" "-" "$(( UPTIME - RUN_UPTIME_BEGIN ))" "exit=$EXIT_STATUS"
}

# Bereitet die Zeiten-CSV vor. Die Datei wird ueber Laeufe hinweg
# fortgeschrieben, damit sich mehrere Laeufe vergleichen lassen, ohne sie erst
# beiseite zu raeumen; die Kopfzeile wird nur geschrieben, wenn die Datei noch
# leer ist oder nicht existiert.
open_build_times_file ()
{
  local -i DOMAIN_COUNT="$1"
  local -i TARGET_COUNT="$2"

  BUILD_RUN_ID="$(date +%s)-$$"

  if [ ! -s "$BUILD_TIMES_FILE" ]; then
    echo "run_id,timestamp,epoch,build_order,phase,template,site_code,target,seconds,note" >"$BUILD_TIMES_FILE"
  fi

  local UPTIME
  read_uptime_as_integer
  RUN_UPTIME_BEGIN="$UPTIME"

  # Mit der erwarteten Schrittzahl laesst sich spaeter sagen, wie weit ein Lauf
  # gekommen ist.
  log_build_time run_start "-" "-" "-" 0 \
                 "domains=$DOMAIN_COUNT targets=$TARGET_COUNT steps=$(( DOMAIN_COUNT * TARGET_COUNT )) sbranch=$SBRANCH"

  trap finish_build_times_file EXIT
  trap 'exit 130' INT
  trap 'exit 143' TERM
}

# Schliesst eine Domain ab: Manifest, Signatur, Site-Verzeichnis. Eine bereits
# abgeschlossene Domain wird uebersprungen - das braucht sowohl der Resume als
# auch der vorgezogene Abschluss unter BUILD_ORDER=domain, damit die Domain am
# Ende nicht ein zweites Mal drankommt.
run_finalize_step ()
{
  local -i site_index="$1"

  if state_has finalize "${ALL_SITE_TEMPLATE_NAMES[$site_index]}" "${ALL_SITE_CODES[$site_index]}"; then
    echo "Ueberspringe site_code ${ALL_SITE_CODES[$site_index]}: schon abgeschlossen."
    drop_target_log_parts "${ALL_SITE_TEMPLATE_NAMES[$site_index]}" "${ALL_SITE_CODES[$site_index]}"
    return
  fi

  status_set finalize - "${ALL_SITE_CODES[$site_index]}"
  get_site_log_filename  "${ALL_SITE_TEMPLATE_NAMES[$site_index]}"  "${ALL_SITE_CODES[$site_index]}"

  local UPTIME
  read_uptime_as_integer
  local STEP_UPTIME_BEGIN="$UPTIME"

  {
    finalize_site "${ALL_SITE_RELBRANCHES[$site_index]}" \
                  "${ALL_SITE_TEMPLATE_NAMES[$site_index]}" \
                  "${ALL_SITE_CODES[$site_index]}"
  } 2>&1 | timestamp_lines | tee --append -- "$LOG_FILENAME"

  # Hinter der Pipeline: jetzt schreibt niemand mehr in das Log dieser Domain.
  finish_site_log "${ALL_SITE_TEMPLATE_NAMES[$site_index]}" "${ALL_SITE_CODES[$site_index]}"

  read_uptime_as_integer
  log_build_time finalize "${ALL_SITE_TEMPLATE_NAMES[$site_index]}" "${ALL_SITE_CODES[$site_index]}" "-" "$(( UPTIME - STEP_UPTIME_BEGIN ))"

  state_mark finalize "${ALL_SITE_TEMPLATE_NAMES[$site_index]}" "${ALL_SITE_CODES[$site_index]}"
  drop_target_log_parts "${ALL_SITE_TEMPLATE_NAMES[$site_index]}" "${ALL_SITE_CODES[$site_index]}"
}

# Baut eine Domain x ein Target und haelt fest, wie lange das gedauert hat.
run_build_step ()
{
  local -i site_index="$1"
  local -i target_index="$2"

  local SITE_CODE="${ALL_SITE_CODES[$site_index]}"
  local TEMPLATE_NAME="${ALL_SITE_TEMPLATE_NAMES[$site_index]}"
  local TARGET="${TARGETS[target_index]}"

  if state_has build "$TEMPLATE_NAME" "$SITE_CODE" "$TARGET"; then
    echo "Ueberspringe site_code $SITE_CODE, Target $TARGET: im abgebrochenen Lauf schon gebaut."
    return
  fi

  get_site_log_filename  "$TEMPLATE_NAME"  "$SITE_CODE"  "$TARGET"
  status_set "$BUILD_PHASE" "$TARGET" "$SITE_CODE"

  local UPTIME
  read_uptime_as_integer
  local STEP_UPTIME_BEGIN="$UPTIME"

  # Ueber net_retry: holt make waehrend des Bauens eine Quelle nach und das
  # Netz ist weg, wartet der Schritt, statt den Lauf zu beenden. Ein echter
  # Fehler kommt unveraendert als Exitcode zurueck, und errexit greift wie
  # vorher. Die Wartezeit zaehlt nicht zur Bauzeit, siehe NET_RETRY_WAITED.
  local STEP_CMD
  printf -v STEP_CMD '{ build_site_target %q %q %q %q; } 2>&1 | timestamp_lines | tee --append -- %q' \
         "${ALL_SITE_RELBRANCHES[$site_index]}" "$TEMPLATE_NAME" "$SITE_CODE" "$TARGET" "$LOG_FILENAME"
  net_retry "Bauschritt $SITE_CODE/$TARGET" "$STEP_CMD" "$LOG_FILENAME"

  read_uptime_as_integer
  local -i ELAPSED="$(( UPTIME - STEP_UPTIME_BEGIN - NET_RETRY_WAITED ))"
  if (( NET_RETRY_WAITED > 0 )); then
    echo "site_code $SITE_CODE, Target $TARGET: $(( NET_RETRY_WAITED / 60 )) min auf das Netz gewartet, nicht in der Bauzeit."
  fi


  local ELAPSED_TIME_STR
  get_human_friendly_elapsed_time "$ELAPSED"
  echo "Fertig: site_code $SITE_CODE, Target $TARGET. Dauer: $ELAPSED_TIME_STR."

  log_build_time build "$TEMPLATE_NAME" "$SITE_CODE" "$TARGET" "$ELAPSED"

  # Erst hier, nach der Pipeline. Mit errexit und pipefail kommt der Ablauf nur
  # bis hierher, wenn make durchgelaufen ist.
  store_target_log "$TEMPLATE_NAME" "$SITE_CODE" "$TARGET"
  state_mark build "$TEMPLATE_NAME" "$SITE_CODE" "$TARGET"

  # Die Bauzeit fuer build-info.txt. Nach state_mark, damit nur gezaehlt wird,
  # was auch als erledigt gilt: ein Abbruch zwischen beiden liesse die Zeit
  # fehlen statt doppelt zaehlen.
  printf '%s/%s\t%s\n' "$TEMPLATE_NAME" "$SITE_CODE" "$ELAPSED" >> "$SITE_SECONDS_FILE"
}

# Targets von der Kommandozeile gewinnen, sonst gelten die aktivierten
# Eintraege von GLUON_TARGETS aus der Build-Konfiguration.
#
# Steht vor dem Bau, weil der Fingerabdruck des Laufs die Targetliste enthaelt:
# eine Fortsetzung mit anderer Liste ist keine Fortsetzung.
declare -a BUILD_TARGETS=()


resolve_targets ()
{
  BUILD_TARGETS=("$@")

  if (( ${#BUILD_TARGETS[@]} == 0 )); then
    local -a ENABLED_TARGETS
    get_enabled_targets
    BUILD_TARGETS=( "${ENABLED_TARGETS[@]}" )
    echo "Baue die ${#BUILD_TARGETS[@]} in der Target-Konfiguration aktivierten Targets."
  else
    # Targets von der Kommandozeile muessen in targets.conf stehen, aktiv oder
    # mit "-" abgeschaltet. Ein Tippfehler faellt so sofort auf, statt dass der
    # Lauf Gluon zuruecksetzt und bis "make clean" weiterlaeuft.
    local T KNOWN
    local -a UNBEKANNT=()
    for T in "${BUILD_TARGETS[@]}"; do
      local FOUND=false
      for KNOWN in "${GLUON_TARGETS[@]}"; do
        if [ "$T" = "${KNOWN#-}" ]; then FOUND=true; break; fi
      done
      if [ "$FOUND" = false ]; then UNBEKANNT+=( "$T" ); fi
    done
    if (( ${#UNBEKANNT[@]} > 0 )); then
      abort "Unbekannte(s) Target(s) auf der Kommandozeile: ${UNBEKANNT[*]}. Targets auf der Kommandozeile muessen in der Target-Konfiguration stehen (aktiv oder mit \"-\" abgeschaltet): ${GLUON_TARGETS[*]#-}"
    fi
    echo "Baue die ${#BUILD_TARGETS[@]} auf der Kommandozeile angegebenen Targets."
  fi
}

# Nach den post-update-Patches: Kennt Gluon jedes Target dieses Laufs? Erst
# jetzt, weil zusaetzliche Targets (etwa ath79-mikrotik) erst durch Patches
# entstehen. Faengt Tippfehler in targets.conf ab, bevor der golden tree baut.
check_targets_known ()
{
  local LISTE T
  LISTE="$(eval "make list-targets $1" 2>/dev/null || true)"
  if [ -z "$LISTE" ]; then
    echo "Warnung: \"make list-targets\" lieferte nichts, die Target-Namen werden nicht geprueft."
    return 0
  fi
  local -a UNBEKANNT=()
  for T in "${TARGETS[@]}"; do
    if ! printf '%s\n' "$LISTE" | grep -qxF -- "$T"; then
      UNBEKANNT+=( "$T" )
    fi
  done
  if (( ${#UNBEKANNT[@]} > 0 )); then
    abort "Gluon kennt das/die Target(s) ${UNBEKANNT[*]} nicht (nach allen Patches). Bekannt: $(printf '%s ' $LISTE)"
  fi
}

# Meldet, was dieser Prozess gerade tut. Der Collector liest das und ordnet
# jede Probe der Phase zu, in der sie entstand.
#
# Ohne das sieht ein Collector nur Systemlast und kann eine untaetige
# prepare-Phase nicht von einem seriellen Imagebau unterscheiden - genau daran
# ist die erste Lastmessung auf unserem Bauhost gescheitert: sie traf die
# prepare-Phase, und aufgefallen ist das nur, weil die aktiven Kerne nie ueber
# 2,2 stiegen.
#
# Eine Datei je Prozess, benannt nach dem Target des Workers oder "main". Die
# Phasen:
#
#   prepare    Baum vorbereiten (make update, Feeds): gut ein Kern
#   golden     Aufbau des golden tree, also mit Kompilierung: hohe Parallelitaet
#   build      ein Imagebau: ueberwiegend seriell - die Last, um die es geht
#   finalize   Manifest, Signatur, Kopie ins Site-Verzeichnis
#
# Geschrieben ueber eine temporaere Datei und mv: der Collector liest also nie
# eine halb geschriebene.
status_set ()
{
  local PHASE="$1" TARGET="${2:--}" DOMAIN="${3:--}"
  local NAME="${WORKER_TARGET:-main}"

  mkdir -p -- "$STATUS_DIR"
  printf 'phase=%s\ntarget=%s\ndomain=%s\nseit=%s\npid=%s\n' \
         "$PHASE" "$TARGET" "$DOMAIN" "$(date +%s)" "$$" > "$STATUS_DIR/$NAME.tmp"
  mv -f -- "$STATUS_DIR/$NAME.tmp" "$STATUS_DIR/$NAME"
}

# Meldet diesen Prozess ab: er tut nichts mehr, was der Collector zuordnen
# muesste.
status_clear ()
{
  rm -f -- "$STATUS_DIR/${WORKER_TARGET:-main}"
}

# Loest WORKERS=auto auf: die Empfehlung des letzten erfolgreichen Laufs,
# sonst WORKERS_AUTO_START. Danach ist WORKERS in jedem Fall eine Zahl.
resolve_workers ()
{
  if [ "$WORKERS" = auto ]; then
    local EMP="$METRICS_DIR/empfehlung.txt"
    if [ -f "$EMP" ]; then
      WORKERS="$(sed -n 's/^empfohlen=//p' "$EMP")"
      echo "WORKERS=auto: $WORKERS laut letztem Lauf - $(sed -n 's/^begruendung=//p' "$EMP")"
    else
      WORKERS="$WORKERS_AUTO_START"
      echo "WORKERS=auto: noch keine Empfehlung, Startwert $WORKERS (WORKERS_AUTO_START)."
    fi
  fi
  if ! [[ "$WORKERS" =~ ^[0-9]+$ ]] || (( WORKERS < 1 )); then
    abort "WORKERS muss eine Zahl ab 1 oder \"auto\" sein, ist \"$WORKERS\"."
  fi
}

# Startet den Collector im Hintergrund, siehe scripts/buildcollect.py.
collector_start ()
{
  [ "$METRICS" = true ] || return 0
  mkdir -p -- "$METRICS_DIR"
  # Live mitlesbar unter images/running/buildinfo/ (wandert am Ende mit ins
  # images-<ts>): Hardlinks auf CSV und Log, keine zweite Schreibstelle. Die
  # Dateien werden vorher angelegt - der Collector oeffnet mit "w", die Shell
  # mit ">", beides kuerzt dieselbe Inode, die Links bleiben gueltig. Geht das
  # nicht (anderes Dateisystem), gibt es eben nur die Kopie am Ende.
  : > "$METRICS_DIR/$BUILD_RUN_ID.csv"
  : > "$METRICS_DIR/$BUILD_RUN_ID.io.csv"
  : > "$METRICS_DIR/$BUILD_RUN_ID.io-top.csv"
  : > "$METRICS_DIR/$BUILD_RUN_ID.log"
  local LIVE="$SANDBOX_DIR/images/running/buildinfo"
  if mkdir -p -- "$LIVE" 2>/dev/null; then
    ln -f -- "$METRICS_DIR/$BUILD_RUN_ID.csv" "$LIVE/$BUILD_RUN_ID.metrics.csv" 2>/dev/null || true
    ln -f -- "$METRICS_DIR/$BUILD_RUN_ID.io.csv" "$LIVE/$BUILD_RUN_ID.io.csv" 2>/dev/null || true
    ln -f -- "$METRICS_DIR/$BUILD_RUN_ID.io-top.csv" "$LIVE/$BUILD_RUN_ID.io-top.csv" 2>/dev/null || true
    ln -f -- "$METRICS_DIR/$BUILD_RUN_ID.log" "$LIVE/$BUILD_RUN_ID.collector.log" 2>/dev/null || true
  fi
  python3 "$BUILDSYS_DIR/scripts/buildcollect.py" \
    "$STATUS_DIR" "$METRICS_DIR/$BUILD_RUN_ID.csv" "$METRICS_DIR/$BUILD_RUN_ID.empfehlung.txt" \
    "$SANDBOX_DIR" "$WORKERS" "$BUILD_RUN_ID" "${#BUILD_TARGETS[@]}" \
    > "$METRICS_DIR/$BUILD_RUN_ID.log" 2>&1 &
  COLLECTOR_PID=$!
  echo "Metriken: $METRICS_DIR/$BUILD_RUN_ID.csv"
}

# Beendet den Collector; er wertet dabei aus. Mit "uebernehmen" wird seine
# Empfehlung zur gueltigen fuer den naechsten Lauf, sonst bleibt sie nur in der
# Datei dieses Laufs.
#
# Nur ein ERFOLGREICHER Lauf darf die Empfehlung setzen. Stirbt ein Lauf etwa
# an Speichermangel, weil zu viele Worker liefen, stammen die Daten davor aus
# der Phase, in der alles noch lief - und die Empfehlung koennte ausgerechnet
# "mehr Worker" lauten.
#
# Idempotent: am normalen Ende und noch einmal im EXIT-Trap gerufen.
collector_stop ()
{
  local UEBERNEHMEN="${1:-}"
  [ -n "$COLLECTOR_PID" ] || return 0
  kill -TERM "$COLLECTOR_PID" 2>/dev/null || true
  wait "$COLLECTOR_PID" 2>/dev/null || true
  COLLECTOR_PID=""
  cat -- "$METRICS_DIR/$BUILD_RUN_ID.log" 2>/dev/null || true
  if [ "$UEBERNEHMEN" = uebernehmen ] && [ -f "$METRICS_DIR/$BUILD_RUN_ID.empfehlung.txt" ]; then
    cp -f -- "$METRICS_DIR/$BUILD_RUN_ID.empfehlung.txt" "$METRICS_DIR/empfehlung.txt"
  fi
}

# Schaetzt vor dem Lauf, ob der Platz reicht, und faellt bei Mangel auf
# weniger Worker oder den seriellen Betrieb zurueck, statt nachts mitten im
# Lauf an einer vollen Platte zu scheitern.
#
# Die Schaetzung, Werte aus build.conf, gemessen am 09./10.09.2026:
#
#   je Domain x Target  SPACE_UNIT_MB   Images (~185 MB im Mittel ueber 22
#                                       Targets), das Paketverzeichnis (je
#                                       site_code, ~35 MB), das gepackte
#                                       Buildlog (~1 MB) und Luft
#   je Target, einmal   SPACE_TARGET_MB die eingesammelten opkg-Feeds
#   je Worker           SPACE_WORKER_BASE_MB + SPACE_WORKER_DOMAIN_MB je
#                                       Domain: das upperdir eines Workers
#                                       (2,8 GB fuer die erste Domain, 0,2 GB
#                                       je weitere)
#   Reserve             SPACE_RESERVE_MB
#
# Reicht es fuer den seriellen Lauf nicht, wird gleich hier abgebrochen - das
# ist der Moment, in dem es nichts kostet. Reicht es seriell, aber nicht fuer
# alle Worker, gibt es so viele Worker, wie passen, laut angekuendigt. Passen
# weniger als zwei, waere das seriell: dann Abbruch, mit --force seriell mit
# der BUILD_ORDER aus der Konfiguration (parallel_fallback).
#
# Bei --resume zaehlen nur die Domains, die noch nicht abgeschlossen sind; der
# Platz der fertigen ist schon belegt. Halb gebaute Domains zaehlen voll -
# lieber zu vorsichtig.
space_check ()
{
  [ "$SPACE_CHECK" = true ] || return 0

  local FREI
  FREI="$(disk_free_mb)"
  if [ -z "$FREI" ]; then
    echo "Platzschaetzung: df liefert fuer $SANDBOX_DIR nichts, wird uebersprungen."
    return 0
  fi

  local -i D=0 i
  local -i T=${#BUILD_TARGETS[@]}
  for (( i=0; i < ${#ALL_SITE_CODES[@]}; i += 1 )); do
    state_has finalize "${ALL_SITE_TEMPLATE_NAMES[$i]}" "${ALL_SITE_CODES[$i]}" || D+=1
  done

  local -i SERIELL=$(( D * T * SPACE_UNIT_MB + T * SPACE_TARGET_MB + SPACE_RESERVE_MB ))
  local -i BASIS=$SPACE_WORKER_BASE_MB
  [ "$GOLDEN_COMPILE" = true ] || BASIS=$SPACE_WORKER_FULL_MB
  local -i JE_WORKER=$(( BASIS + D * SPACE_WORKER_DOMAIN_MB ))

  local ZUSATZ=""
  (( WORKERS > 1 )) && ZUSATZ=", dazu ~$(( JE_WORKER / 1024 )) GB je Worker"
  echo "Platz: $(( FREI / 1024 )) GB frei unter $SANDBOX_DIR; gebraucht ~$(( SERIELL / 1024 )) GB fuer $D Domains x $T Targets$ZUSATZ."

  if (( FREI < SERIELL )); then
    abort "Der Platz reicht nicht einmal fuer den seriellen Lauf: $(( FREI / 1024 )) GB frei, ~$(( SERIELL / 1024 )) GB gebraucht. Alte images-* wegraeumen, weniger Domains bauen, oder die Schaetzung in build.conf (SPACE_*) anpassen, falls sie fuer diesen Host zu hoch liegt."
  fi

  (( WORKERS > 1 )) || return 0

  local -i PASSEN=$(( (FREI - SERIELL) / JE_WORKER ))
  (( PASSEN >= WORKERS )) && return 0

  if (( PASSEN >= 2 )); then
    fat_warning "Platz reicht fuer $PASSEN statt $WORKERS Worker - dieser Lauf baut mit WORKERS=$PASSEN."
    DEGRADIERT+=( "WORKERS=$PASSEN statt $WORKERS: Plattenplatz" )
    WORKERS=$PASSEN
  else
    # Der Lauf ist hier schon angelegt (prepare_run_state). Nach dem
    # Aufraeumen geht es mit --resume weiter, seriell mit --resume --force.
    parallel_fallback "Plattenplatz" \
      "Der Lauf ist schon angelegt: danach mit --resume weiter." \
      "Platz: $(( FREI / 1024 )) GB frei, gebraucht ~$(( SERIELL / 1024 )) GB seriell plus ~$(( JE_WORKER / 1024 )) GB je Worker." \
      "Es passt kein zweiter Worker." \
      "" \
      "Abhilfe: alte images-* wegraeumen, weniger Domains bauen, oder die" \
      "Schaetzung in build.conf (SPACE_*) anpassen."
  fi
}

# Umfang des Laufs an den Anfang des Logs und in die Zustandsdatei, die
# imageslive unter running/ zeigt. Erst nach space_check, denn der kann die
# Worker-Zahl noch senken. Wirksam sind hoechstens so viele Worker wie
# Targets. Bei --resume kommt eine weitere workers-Zeile nach "resumed=" dazu.
announce_run_scope ()
{
  local -i D=${#ALL_SITE_TEMPLATE_NAMES[@]} T=${#BUILD_TARGETS[@]}
  local -i W=$(( WORKERS < T ? WORKERS : T ))
  local ART="seriell"
  if (( W > 1 )); then
    ART="parallel"
    [ "$GOLDEN_COMPILE" = true ] || ART="parallel, Baum je Target"
  fi
  echo "Umfang: $D Domains x $T Targets = $(( D * T )) Bauschritte, $W Worker ($ART)."
  echo "workers=$W" >> "$STATE_FILE"
}

# Uebernimmt im Worker den Zustand des Hauptlaufs. Ohne Pruefung und ohne
# Meldung: beides hat der Hauptprozess schon getan (state_init oder
# state_resume), und der Fingerabdruck muss hier nicht erneut verglichen
# werden - der Worker wurde von genau diesem Lauf gestartet.
#
# SBRANCH darf der Worker keinesfalls selbst berechnen: bei SBRANCH_MODE=date
# wechselt er stuendlich, ein Worker, der eine Stunde nach dem Hauptprozess
# startet, stuende sonst mit anderem Releasestring im selben Manifest.
state_attach ()
{
  STATE_FILE="$SANDBOX_DIR/images/running/.build-state"
  [ -f "$STATE_FILE" ] || abort "Worker: keine Zustandsdatei $STATE_FILE - er muss vom Hauptlauf gestartet werden."

  SBRANCH="$(sed -n 's/^sbranch=//p' "$STATE_FILE")"
  DATE_SUFFIX="$(sed -n 's/^date_suffix=//p' "$STATE_FILE")"
  GLUON_SITE_VERSION="$(sed -n 's/^site_version=//p' "$STATE_FILE")"

  # Die Laufkennung kommt ueber die Umgebung, damit die Zeilen des Workers in
  # BUILD_TIMES_FILE demselben Lauf zugeordnet werden wie die des Hauptprozesses.
  : "${BUILD_RUN_ID:?Worker ohne BUILD_RUN_ID - er muss vom Hauptlauf gestartet werden.}"
}

# Bereitet den Gluon-Baum vor und schreibt dabei prepare.log. Aus
# build_all_images herausgezogen, weil der Parallelbetrieb es nur fuer den
# Aufbau des golden tree braucht, und dann mit erzwungenem Reset und Clean.
run_prepare ()
{
  local PREPARE_LOG_FILENAME="$SANDBOX_DIR/assembled/prepare.log"
  echo "Bereite den Gluon-Baum vor. Das Log: $PREPARE_LOG_FILENAME"
  status_set prepare

  local UPTIME
  read_uptime_as_integer
  local PREPARE_UPTIME_BEGIN="$UPTIME"

  {
    prepare_gluon_tree "${ALL_SITE_RELBRANCHES[0]}" \
                       "${ALL_SITE_GLUON_BRANCHES[0]}" \
                       "${ALL_SITE_TEMPLATE_NAMES[0]}" \
                       "${ALL_SITE_CODES[0]}"
  } 2>&1 | timestamp_lines | tee -- "$PREPARE_LOG_FILENAME"

  read_uptime_as_integer
  log_build_time prepare "-" "-" "-" "$(( UPTIME - PREPARE_UPTIME_BEGIN ))"
}

# Laeuft IM Worker: baut genau ein Target ueber alle Domains. Was schon
# erledigt ist - im golden-Aufbau die erste Domain, beim --resume alles
# Fertige -, ueberspringt run_build_step selbst anhand der Zustandsdatei.
worker_run ()
{
  local WORKER_TARGET="$1"
  # run_build_step liest das Target ueber TARGETS[target_index]; im Worker
  # gibt es genau eins.
  local -a TARGETS=( "$WORKER_TARGET" )
  local -i site_index

  # Erst jetzt in den Baum wechseln, nicht schon beim Start: der Mount liegt
  # inzwischen darueber, und ein vorher betretenes Verzeichnis zeigte noch auf
  # den golden tree darunter.
  cd -- "$GLUON_DIR"

  if [ "$GOLDEN_COMPILE" != true ]; then
    worker_download "$WORKER_TARGET"
  fi

  for (( site_index=0; site_index < ${#ALL_SITE_RELBRANCHES[@]}; site_index += 1 )); do
    run_build_step "$site_index" 0
  done

  status_clear
}

# Laeuft IM Worker, nur bei GOLDEN_COMPILE=false: holt die Quellen seines
# Targets, bevor die erste Domain baut - was download_sources sonst im prepare
# fuer alle Targets nacheinander tat. So verteilt sich der Schritt auf die
# Worker und laeuft neben den Bauschritten der anderen her.
#
# Unter einer Sperre ($OVL_DIR/download.lock), immer nur ein Worker zugleich:
# openwrt/dl ist fuer alle Worker dasselbe Verzeichnis (OVL_SHARE), und zwei
# gleichzeitige Downloads derselben Datei schrieben in dieselbe .dl-Datei.
# Ein Schritt dauert ~1:40 min, davon fast alles config und Paketscan; beim
# Hochfahren wartet der vierte Worker also gut 5 min, danach kaum noch.
#
# Die Ausgabe geht vorn in das Log der ersten Domain (build-<target>.log),
# die Zeit als Phase "download" in build-times.csv, mit der Wartezeit auf die
# Sperre in der Notiz. Sind alle Domains des Targets schon gebaut (--resume),
# entfaellt der Schritt.
worker_download ()
{
  local TARGET="$1"

  if (( DOWNLOAD_ATTEMPTS <= 0 )); then
    echo "Download-Schritt uebersprungen (DOWNLOAD_ATTEMPTS ist $DOWNLOAD_ATTEMPTS)."
    return 0
  fi

  local -i i OFFEN=0
  for (( i=0; i < ${#ALL_SITE_CODES[@]}; i += 1 )); do
    if ! state_has build "${ALL_SITE_TEMPLATE_NAMES[$i]}" "${ALL_SITE_CODES[$i]}" "$TARGET"; then
      OFFEN+=1
    fi
  done
  if (( OFFEN == 0 )); then
    return 0
  fi

  local TEMPLATE_NAME="${ALL_SITE_TEMPLATE_NAMES[0]}" SITE_CODE="${ALL_SITE_CODES[0]}"
  local ARGS
  build_make_args "${ALL_SITE_RELBRANCHES[0]}" "$TEMPLATE_NAME" "$SITE_CODE"
  get_site_log_filename "$TEMPLATE_NAME" "$SITE_CODE" "$TARGET"

  status_set download "$TARGET" "-"

  local UPTIME
  read_uptime_as_integer
  local -i TC="$UPTIME"

  # Gluons "make config" (Site-Pruefung, prepare-tmpinfo mit Paketscan,
  # defconfig) vor der Sperre: er fasst openwrt/dl nicht an und lief bisher
  # unter der Sperre mit, gut 1:30 der ~2 min. In 26112222bro warteten die
  # Worker zusammen 18 min auf die Sperre. Unter ihr wiederholt "make
  # download" den config-Schritt, mit fertigem Scan in rund 30 s.
  local CONFIG_CMD CONFIG_STEP
  printf -v CONFIG_CMD "make config GLUON_TARGET=%q  %s"  "$TARGET"  "$ARGS"
  printf -v CONFIG_STEP '{ echo "Konfiguriere Target %s vor dem Download-Lock ..."; echo %q; %s; } 2>&1 | timestamp_lines | tee --append -- %q' \
         "$TARGET" "$CONFIG_CMD" "$CONFIG_CMD" "$LOG_FILENAME"
  # Wie unten als einfache Anweisung: scheitert config, beendet errexit
  # den Worker.
  eval "$CONFIG_STEP"

  read_uptime_as_integer
  local -i T0="$UPTIME"
  local -i LOCK_FD
  exec {LOCK_FD}> "$OVL_DIR/download.lock"
  flock "$LOCK_FD"
  read_uptime_as_integer
  local -i T1="$UPTIME"

  local MAKE_CMD STEP_CMD
  printf -v MAKE_CMD "make download GLUON_TARGET=%q  %s"  "$TARGET"  "$ARGS"
  printf -v STEP_CMD '{ echo "Lade die Quellen fuer Target %s (Wartezeit auf den Lock %ss) ..."; echo %q; %s; } 2>&1 | timestamp_lines | tee --append -- %q' \
         "$TARGET" "$(( T1 - T0 ))" "$MAKE_CMD" "$MAKE_CMD" "$LOG_FILENAME"
  # Als einfache Anweisung, nicht hinter "||" (siehe net_retry): scheitert
  # der Download, beendet errexit den Worker, und die Sperre faellt mit ihm.
  net_retry "make download ($TARGET)" "$STEP_CMD" "$LOG_FILENAME"

  exec {LOCK_FD}>&-
  read_uptime_as_integer
  log_build_time download "$TEMPLATE_NAME" "$SITE_CODE" "$TARGET" \
                 "$(( UPTIME - T1 - NET_RETRY_WAITED ))" "lock_wait=$(( T1 - T0 )) config=$(( T0 - TC ))"
}

# Startet einen Worker fuer ein Target, im Hintergrund, in einem frischen
# Overlay. Die Ausgabe geht nach $OVL_DIR/<target>.log - neben dem
# Overlay-Verzeichnis, nicht darin, damit sie das Verwerfen ueberlebt und bei
# einem Fehler noch nachzulesen ist. Die eigentlichen Buildlogs schreibt der
# Worker ohnehin je Domain nach build-<target>.log.
start_worker ()
{
  local TARGET="$1"
  local W="$OVL_DIR/$TARGET"

  ovl_discard_dir "$W"
  mkdir -p -- "$W/lower" "$W/upper" "$W/work" "$W/tmp"

  echo "Worker startet: $TARGET  (Ausgabe: $W.log)"

  # Aus SANDBOX_DIR heraus, nicht aus dem Gluon-Baum, in dem der Hauptprozess
  # gerade steht: dessen Pfad wird gleich ueberlagert, ein cwd dort saehe den
  # alten Baum statt des Overlays. build.sh verlangt ohnehin sein eigenes
  # Verzeichnis als cwd.
  #
  # Die Targetliste wird vollstaendig durchgereicht, damit BUILD_TARGETS im
  # Worker dieselbe ist - sie geht in das Zusammensetzen der Logs und in die
  # Fingerabdruecke ein.
  (
    cd -- "$SANDBOX_DIR"
    export BUILD_RUN_ID
    # Wie viele Worker gleichzeitig laufen koennen, fuer die Job-Zahl je
    # Worker (JOB_COUNT in build_site_target).
    export PAR_WORKERS="$(( WORKERS < ${#BUILD_TARGETS[@]} ? WORKERS : ${#BUILD_TARGETS[@]} ))"
    # Am Overlay vorbei auf den golden tree, siehe ovl-enter.sh: was ein
    # Worker herunterlaedt, landet im gemeinsamen dl/ und ueberlebt das
    # Verwerfen seines upperdir - fuer die anderen Worker und den naechsten
    # Lauf. Vorher blieb es im upperdir und war mit ihm weg.
    export OVL_SHARE="openwrt/dl"
    # Eigenes Temp-Verzeichnis je Worker. /tmp teilen sich alle Worker, die
    # Namespaces trennen nur Benutzer und Mounts. luarocks 2.2.2 (luaposix
    # und andere Lua-Pakete) legt dort luarocks_<name>-<Zufallszahl> an, mit
    # math.randomseed(os.time()): zwei Worker im selben Sekundentakt bekommen
    # dasselbe Verzeichnis, und einer raeumt dem anderen die Dateien weg
    # (25.11.2026: ath79-generic und x86-64, beide luaposix-6014, "Failed
    # producing checksum ... syslog.so"). luarocks liest TMP, nicht TMPDIR;
    # TMPDIR setzt OpenWrt in rules.mk ohnehin auf openwrt/tmp im Overlay.
    # Beide hier, damit auch Werkzeuge ausserhalb von make nicht kollidieren.
    # Liegt in $W und geht mit dem Overlay-Verzeichnis weg.
    export TMP="$W/tmp" TMPDIR="$W/tmp"
    # setsid: eigene Prozessgruppe. Ein Signal an den Worker allein erreichte
    # sein make nicht - das ist ein Kind des Workers. An die Gruppe gerichtet
    # trifft es alles, was der Worker gestartet hat, und nicht den Hauptprozess.
    # Ohne fork, weil die Subshell kein Gruppenleiter ist; die PID in $! bleibt
    # also die des Workers, und damit auch die Gruppennummer.
    exec setsid unshare -Urm "$BUILDSYS_DIR/scripts/ovl-enter.sh" \
      "$GLUON_DIR" "$W" "$GLUON_DIR" "$(id -u)" "$(id -g)" \
      "$BUILD_SH" "--worker=$TARGET" \
      "$BUILD_CONF_FILE" "$TARGETS_CONF_FILE" "$DOMAINS_CONF_FILE" "${BUILD_TARGETS[@]}"
  ) > "$W.log" 2>&1 &
}

# Der Scheduler: haelt bis zu WORKERS Worker gleichzeitig am Laufen, einen je
# Target, und startet fuer jedes fertige Target das naechste.
#
# Ein Worker je Target statt eines langlebigen Workers, der mehrere Targets
# aus einer Warteschlange nimmt: ein Worker kann sein upperdir nicht verwerfen,
# solange er darin laeuft - es wuechse ueber alle seine Targets. So bleibt
# jedes Delta bei einem Target (gemessen ~2,8 GB plus ~0,2 GB je Domain).
#
# Versetzter Start nur beim Hochfahren: die Last eines Builds ist bimodal,
# gleichzeitig gestartete Worker liefen anfangs synchron durch dieselben
# Phasen und ihre Vollastspitzen kollidierten. Danach driften sie ohnehin
# auseinander, ein Nachruecker startet sofort.
#
# Scheitert ein Worker, werden keine neuen mehr gestartet, die laufenden aber
# zu Ende gebracht: ihre Targets sind dann per state_mark gesichert, und ein
# --resume baut nur noch das Gescheiterte. Sofort alle abzubrechen verwarf
# die Arbeit aller anderen.
# Anfang und Ende der Parallelphase (Epoch), fuer den Worker-Verkehr in
# Erlang im Kasten am Ende, siehe print_run_summary.
PAR_START_EPOCH=""
PAR_END_EPOCH=""

# Ordnet die Targets fuer die Warteschlange: die laengsten zuerst (LPT,
# "longest processing time first"). Sonst startet ein grosses Target womoeglich
# als letztes und laeuft allein weiter, waehrend die anderen Worker schon
# fertig sind - auf unserem Bauhost lief so die zweite Welle 13-18 min mit 2 von 6
# Workern. Die Dauer ist der Mittelwert der Bauschritte des Targets in dessen
# juengstem frueheren Lauf laut BUILD_TIMES_FILE. Targets ohne Vorgeschichte
# kommen nach vorn: unbekannt kann auch gross heissen. Gibt die Targets
# zeilenweise aus.
order_targets_by_duration ()
{
  local -A DAUER=()
  local T SEK
  if [ -f "$BUILD_TIMES_FILE" ]; then
    while read -r SEK T; do
      DAUER[$T]="$SEK"
    done < <(awk -F, -v self="${BUILD_RUN_ID:-}" '
      $5 == "build" && $1 != self && $9 ~ /^[0-9]+$/ {
        if ($3 + 0 > last[$8] + 0) { last[$8] = $3; run[$8] = $1 }
        s[$8 SUBSEP $1] += $9; n[$8 SUBSEP $1]++
      }
      END { for (t in run) { k = t SUBSEP run[t]; printf "%d %s\n", s[k] / n[k], t } }
    ' "$BUILD_TIMES_FILE")
  fi
  # if statt "&&"/"||": unter errexit und pipefail liesse ein letztes
  # fehlschlagendes [ ... ] die Schleife und damit die Funktion scheitern.
  for T in "$@"; do
    if [ -z "${DAUER[$T]:-}" ]; then echo "$T"; fi
  done
  for T in "$@"; do
    if [ -n "${DAUER[$T]:-}" ]; then echo "${DAUER[$T]} $T"; fi
  done | sort -rn -k1,1 | awk '{ print $2 }'
  return 0
}

run_parallel ()
{
  local -a WARTESCHLANGE=()
  mapfile -t WARTESCHLANGE < <(order_targets_by_duration "${BUILD_TARGETS[@]}")
  local -a GESCHEITERT=()
  local -i GESTARTET=0
  local PID TARGET RC

  echo "Parallelbetrieb: ${#WARTESCHLANGE[@]} Targets, bis zu $WORKERS Worker, ${WORKER_START_DELAY}s Versatz beim Hochfahren."
  echo "Reihenfolge (laengste zuerst, nach dem letzten Lauf): ${WARTESCHLANGE[*]}"
  PAR_START_EPOCH="$(date +%s)"

  while (( ${#WARTESCHLANGE[@]} > 0 || ${#WORKER_LAUFEND[@]} > 0 )); do

    while (( ${#GESCHEITERT[@]} == 0 && ${#WARTESCHLANGE[@]} > 0 && ${#WORKER_LAUFEND[@]} < WORKERS )); do
      if (( GESTARTET > 0 && GESTARTET < WORKERS )); then
        sleep "$WORKER_START_DELAY"
      fi
      TARGET="${WARTESCHLANGE[0]}"
      WARTESCHLANGE=( "${WARTESCHLANGE[@]:1}" )
      start_worker "$TARGET"
      WORKER_LAUFEND[$!]="$TARGET"
      GESTARTET+=1
    done

    (( ${#WORKER_LAUFEND[@]} > 0 )) || break

    # Mit den PIDs, nicht ohne: sonst wartete wait -n auch auf andere
    # Hintergrundprozesse dieses Laufs. Mit errexit fuehrte ein Exitcode
    # ungleich null sofort zum Abbruch - daher das "|| RC=$?".
    RC=0
    wait -n -p PID "${!WORKER_LAUFEND[@]}" || RC=$?
    TARGET="${WORKER_LAUFEND[$PID]}"
    unset "WORKER_LAUFEND[$PID]"

    if (( RC == 0 )); then
      echo "Worker fertig: $TARGET"
      ovl_discard_dir "$OVL_DIR/$TARGET"
    else
      echo "Worker GESCHEITERT: $TARGET (Exitcode $RC) - siehe $OVL_DIR/$TARGET.log. Es werden keine weiteren gestartet, die laufenden ($((${#WORKER_LAUFEND[@]}))) noch zu Ende gebracht." >&2
      # Das Ende seines Logs hierher, damit die Ursache im Hauptlauf steht und
      # nicht nur ein Verweis auf eine Datei, die bei voller Platte leer sein
      # kann. Die ausfuehrlichen Buildlogs liegen je Domain in
      # assembled/<template>/<domain>/build-$TARGET.log.
      echo "  Letzte Zeilen von $OVL_DIR/$TARGET.log:" >&2
      tail -n 25 -- "$OVL_DIR/$TARGET.log" 2>/dev/null | sed 's/^/    | /' >&2 || true
      report_disk_if_full
      GESCHEITERT+=( "$TARGET" )
      # Overlay bewusst stehen lassen: sein upperdir zeigt, wie weit der
      # Worker kam.
    fi
  done

  PAR_END_EPOCH="$(date +%s)"

  if (( ${#GESCHEITERT[@]} > 0 )); then
    abort "${#GESCHEITERT[@]} Target(s) gescheitert: ${GESCHEITERT[*]}. Die uebrigen sind gebaut und gesichert; mit --resume wird nur noch das Gescheiterte gebaut."
  fi
}

# prepare.log gehoert zum golden tree: es beschreibt, was in ihm steckt.
# Entfaellt prepare, weil der Fingerabdruck stimmt, fehlte es sonst in
# assembled/ (das jeder Lauf abraeumt), und mit ihm die Patchliste in
# build-info.txt und prepare.log im site-Verzeichnis. Darum liegt eine Kopie
# neben dem Fingerabdruck und kommt zurueck, wenn prepare entfaellt.
GOLDEN_PREPARE_LOG_FILE_NAME="golden.prepare.log"

golden_prepare_log_save ()
{
  local LOG="$SANDBOX_DIR/assembled/prepare.log"
  [ -f "$LOG" ] || return 0
  cp -- "$LOG" "$OVL_DIR/$GOLDEN_PREPARE_LOG_FILE_NAME"
}

golden_prepare_log_restore ()
{
  local KOPIE="$OVL_DIR/$GOLDEN_PREPARE_LOG_FILE_NAME"
  if [ -f "$KOPIE" ]; then
    mkdir -p -- "$SANDBOX_DIR/assembled"
    cp -- "$KOPIE" "$SANDBOX_DIR/assembled/prepare.log"
    echo "prepare.log vom Aufbau dieses golden tree uebernommen."
  else
    echo "Kein prepare.log zum golden tree (aelterer Aufbau): build-info.txt bleibt ohne Patchliste."
  fi
}

# Parallelbetrieb: golden tree sicherstellen, dann alle Targets parallel.
#
# GOLDEN_COMPILE=false (Baum je Target): der golden tree wird nur vorbereitet
# - Reset, Patches, make update, make clean, Download - und nicht seriell
# durchgebaut. Jeder Worker baut sein Target ueber ALLE Domains in seinem
# Overlay, die erste eingeschlossen; die serielle golden-Phase entfaellt.
# Lohnt bei wenigen Domains (Multidomain: key und nokey), wo golden die
# meiste Zeit kostete (26111803bro: 120 von 181 min). Die Toolchains liegen
# weiter im Baum: Gluons make clean raeumt nur build_dir/target-*,
# staging_dir/target-* und bin/, nicht toolchain-* und host.
#
# Der Fingerabdruck traegt den Modus mit: "<fp>" heisst durchgebaut,
# "<fp> prepared" nur vorbereitet. Ein durchgebauter Baum taugt auch fuer
# GOLDEN_COMPILE=false (die Worker bauen dann inkrementell darauf), ein nur
# vorbereiteter nicht fuer true - dort wird golden neu gebaut.
build_parallel ()
{
  local GFP
  GFP="$(golden_fingerprint "${ALL_SITE_GLUON_BRANCHES[0]}")"
  local IST=""
  [ -f "$GOLDEN_FP_FILE" ] && IST="$(cat -- "$GOLDEN_FP_FILE")"

  if [ "$IST" = "$GFP" ]; then
    echo "Golden tree ist aktuell (Fingerabdruck ${GFP:0:16}) - prepare entfaellt, der Baum bleibt unberuehrt."
    golden_prepare_log_restore
  elif [ "$GOLDEN_COMPILE" != true ] && [ "$IST" = "$GFP prepared" ]; then
    echo "Golden tree ist aktuell vorbereitet (Fingerabdruck ${GFP:0:16}) - prepare entfaellt, die Worker bauen jedes Target ganz."
    golden_prepare_log_restore
  elif [ "$GOLDEN_COMPILE" != true ]; then
    echo "Baum je Target (GOLDEN_COMPILE=false): golden tree wird nur vorbereitet (prepare mit Reset und Clean), dann bauen die Worker jedes Target ueber alle Domains."

    rm -f -- "$GOLDEN_FP_FILE"
    local GITRESET=true
    local MAKECLEAN=true
    local DOWNLOAD_IN_WORKER=true
    run_prepare

    mkdir -p -- "$OVL_DIR"
    golden_prepare_log_save
    echo "$GFP prepared" > "$GOLDEN_FP_FILE"
    echo "Golden tree vorbereitet (Fingerabdruck ${GFP:0:16})."
  else
    echo "Golden tree fehlt oder ist veraltet - er wird neu gebaut: prepare mit Reset und Clean, dann die erste Domain seriell ueber alle Targets."

    # Vorher weg, damit ein abgebrochener Aufbau nicht als gueltig gilt.
    rm -f -- "$GOLDEN_FP_FILE"

    # Fuer diesen Aufbau erzwungen, gleich wie konfiguriert: der golden tree
    # ist nur dann ein definierter Stand, wenn er von Grund auf entsteht.
    local GITRESET=true
    local MAKECLEAN=true
    run_prepare

    # Direkt im Baum, ohne Overlay - genau das soll ja im golden tree bleiben.
    # Als "golden" gemeldet: das ist Kompilierung, deren Last der Collector
    # nicht mit der eines Imagebaus vermengen darf.
    local BUILD_PHASE="golden"
    local -a TARGETS=( "${BUILD_TARGETS[@]}" )
    local -i target_index
    for (( target_index=0; target_index < ${#TARGETS[@]}; target_index += 1 )); do
      run_build_step 0 "$target_index"
    done

    mkdir -p -- "$OVL_DIR"
    golden_prepare_log_save
    echo "$GFP" > "$GOLDEN_FP_FILE"
    echo "Golden tree steht (Fingerabdruck ${GFP:0:16})."
  fi

  write_run_origin voll || true

  # Der Hauptprozess wartet jetzt nur noch auf die Worker und meldet sich ab.
  # Blieb seine Statusdatei auf "golden" stehen, verwarf der Collector jede
  # Probe des Parallelbetriebs (Bedingung: niemand in golden/prepare) - im
  # ersten Lauf auf unserem Bauhost gab es so 0 von 6887 Proben mit allen Workern belegt.
  status_clear

  # Die Worker reichen openwrt/dl aus dem golden tree durch (OVL_SHARE in
  # start_worker). Das Verzeichnis muss dafuer schon dastehen: nach einem
  # prepare ohne Download (GOLDEN_COMPILE=false) gibt es es auf einem frischen
  # Baum noch nicht.
  mkdir -p -- "$GLUON_DIR/openwrt/dl"

  # Auch bei wiederverwendetem golden tree, dort lief kein prepare.
  apk_key_install

  run_parallel
}

# Eckdaten des fertigen Laufs in einem Kasten, als Letztes im Log: Dauer,
# Umfang, Zahl der Images, Groessen, freier Platz. Groessen per du, Images
# ohne die .manifest-Dateien gezaehlt.
print_run_summary ()
{
  local DIR="$1"
  local -i SEK="$2"
  local -i D=${#ALL_SITE_RELBRANCHES[@]} T=${#BUILD_TARGETS[@]}
  # prepare-Zeit dieses Laufs aus der Zeiten-CSV (Spalten: run_id,...,phase
  # an 5., seconds an 9. Stelle)
  local -i PREP=0
  if [ -f "$BUILD_TIMES_FILE" ]; then
    PREP=$(awk -F, -v r="$BUILD_RUN_ID" '$1 == r && $5 == "prepare" { s += $9 } END { print s + 0 }' "$BUILD_TIMES_FILE")
  fi
  local ZEIT
  printf -v ZEIT '%d h %02d min' $(( SEK / 3600 )) $(( SEK % 3600 / 60 ))
  if (( D > 0 )); then
    ZEIT+="  (prepare $(( PREP / 60 )) min, je Domain im Mittel $(( (SEK - PREP) / D / 60 )) min)"
  fi

  local MODUS="seriell, BUILD_ORDER=$BUILD_ORDER"
  (( WORKERS > 1 )) && MODUS="parallel, $WORKERS Worker"

  local -i N_SYS N_FAC N_OTH
  N_SYS=$(find "$DIR" -path '*/sysupgrade/*' -type f ! -name '*.manifest*' 2>/dev/null | wc -l)
  N_FAC=$(find "$DIR" -path '*/factory/*' -type f 2>/dev/null | wc -l)
  N_OTH=$(find "$DIR" -path '*/other/*' -type f 2>/dev/null | wc -l)

  # Groessen in KB: gesamt, Pakete, opkg-Feeds, Logs; Images = der Rest
  local -i KB_ALL KB_PKG=0 KB_OPKG=0 KB_LOG
  KB_ALL=$(du -sk "$DIR" 2>/dev/null | cut -f1)
  [ -d "$DIR/packages" ] && KB_PKG=$(du -sk "$DIR/packages" | cut -f1)
  local O
  for O in "$DIR"/opkg-*; do
    [ -d "$O" ] && KB_OPKG+=$(du -sk "$O" | cut -f1)
  done
  KB_LOG=$(find "$DIR" -name '*.log*' -type f -printf '%s\n' 2>/dev/null | awk '{ s += $1 } END { print int(s / 1024) }')
  local -i KB_IMG=$(( KB_ALL - KB_PKG - KB_OPKG - KB_LOG ))
  kb () { awk -v k="$1" 'BEGIN { if (k >= 1048576) printf "%.1f GB", k / 1048576; else if (k >= 1024) printf "%.0f MB", k / 1024; else printf "%d KB", k }'; }

  # Worker-Verkehr in Erlang: Summe der Schrittzeiten, die in der
  # Parallelphase fertig wurden (strikt nach ihrem Beginn - der letzte Schritt
  # des golden tree endet oft in derselben Sekunde), durch deren Wandzeit - die mittlere Zahl
  # gleichzeitig belegter Worker (A. K. Erlang, Telefonvermittlung).
  # Ein Worker je Target: mehr als T laufen nie gleichzeitig.
  local ERL="" WIRKSAM_TXT=""
  local -i WIRKSAM=$(( WORKERS < T ? WORKERS : T ))
  (( WIRKSAM < WORKERS )) && WIRKSAM_TXT=", $WORKERS konfiguriert"
  if [ -n "$PAR_START_EPOCH" ] && [ -n "$PAR_END_EPOCH" ] && [ -f "$BUILD_TIMES_FILE" ] \
     && (( PAR_END_EPOCH > PAR_START_EPOCH )); then
    ERL=$(awk -F, -v r="$BUILD_RUN_ID" -v a="$PAR_START_EPOCH" -v w="$(( PAR_END_EPOCH - PAR_START_EPOCH ))" -v n="$WIRKSAM" -v x="$WIRKSAM_TXT" \
      '$1 == r && ($5 == "build" || $5 == "download") && $3 > a { s += $9; if ($5 == "build") k++ }
       END { if (k) printf "%.1f Erl von %d%s  (Parallelphase %d min, %d Bauschritte)", s / w, n, x, w / 60, k }' "$BUILD_TIMES_FILE")
  fi
  # Download je Worker (GOLDEN_COMPILE=false, worker_download): Zeit ohne
  # die Wartezeit auf die Sperre, die steht in der Notiz.
  local DL=""
  if [ -f "$BUILD_TIMES_FILE" ]; then
    DL=$(awk -F, -v r="$BUILD_RUN_ID" \
      '$1 == r && $5 == "download" { s += $9; k++; if (match($10, /lock_wait=[0-9]+/)) w += substr($10, RSTART + 10, RLENGTH - 10) }
       END { if (k) printf "%d Targets in den Workern, zusammen %d min, auf die Sperre gewartet %d min", k, s / 60, w / 60 }' "$BUILD_TIMES_FILE")
  fi

  local FREI
  FREI="$(disk_free_mb)"

  local BALKEN="=============================================================================="
  echo
  echo "$BALKEN"
  printf ' %-8s %s\n' "Lauf" "$SBRANCH -> images/${DIR##*/}  ($MODUS)"
  [ -n "${RELEASE_REBUILD_NOTE:-}" ] && printf ' %-8s %s\n' "Nachbau" "$RELEASE_REBUILD_NOTE"
  printf ' %-8s %s\n' "Dauer" "$ZEIT"
  printf ' %-8s %s\n' "Umfang" "$D Domains x $T Targets = $(( D * T )) Bauschritte"
  [ -n "$ERL" ] && printf ' %-8s %s\n' "Worker" "$ERL"
  [ -n "$DL" ] && printf ' %-8s %s\n' "Download" "$DL"
  printf ' %-8s %s\n' "Images" "$(( N_SYS + N_FAC + N_OTH )) (sysupgrade $N_SYS, factory $N_FAC, other $N_OTH)"
  printf ' %-8s %s\n' "Groesse" "$(kb "$KB_ALL"): Images $(kb "$KB_IMG"), Pakete $(kb "$KB_PKG"), opkg $(kb "$KB_OPKG"), Logs $(kb "$KB_LOG")"
  [ -n "$FREI" ] && printf ' %-8s %s\n' "Platte" "$(( FREI / 1024 )) GB frei unter $SANDBOX_DIR"
  echo "$BALKEN"
}

# Vervollstaendigt <images-dir>/buildinfo/: was man braucht, um einen Lauf zu
# beurteilen, ohne auf dem Buildhost suchen zu muessen. Waehrend des Laufs
# liegen dort schon CSV und Log des Collectors (live, siehe collector_start).
# Alles klein (KB):
#   <lauf>.empfehlung.txt   Empfehlung und Kennzahlen des Collectors
#   <lauf>.collector.log    seine Ergebniszeile
#   <lauf>.metrics.csv.gz   die 1-s-Proben (CPU, iowait, Platte, steal, Phasen)
#   <lauf>.io.csv.gz        Lese-/Schreiblast je Worker und Sekunde
#   <lauf>.io-top.csv.gz    die staerksten Prozessnamen je Worker, alle 10 s
#   <lauf>.build-times.csv  die Schrittzeiten dieses Laufs aus BUILD_TIMES_FILE
#   <lauf>.summary.txt      der Kasten vom Laufende (schreibt der Aufrufer)
write_buildinfo ()
{
  # Nichts davon darf den fertigen Lauf noch scheitern lassen (errexit,
  # pipefail): jeder Schritt ist optional.
  local BI="$1/buildinfo" ID="$BUILD_RUN_ID"
  mkdir -p -- "$BI" || return 0
  if [ "$METRICS" = true ]; then
    if [ -f "$METRICS_DIR/$ID.empfehlung.txt" ]; then cp -f -- "$METRICS_DIR/$ID.empfehlung.txt" "$BI/" || true; fi
    # Log und CSV sind waehrend des Laufs als Hardlink schon da (collector_start).
    if [ -f "$METRICS_DIR/$ID.log" ] && ! [ "$METRICS_DIR/$ID.log" -ef "$BI/$ID.collector.log" ]; then
      cp -f -- "$METRICS_DIR/$ID.log" "$BI/$ID.collector.log" || true
    fi
    if [ -f "$METRICS_DIR/$ID.csv" ] && gzip -9c -- "$METRICS_DIR/$ID.csv" > "$BI/$ID.metrics.csv.gz"; then
      rm -f -- "$BI/$ID.metrics.csv"
    fi
    local IO
    for IO in io io-top; do
      if [ -f "$METRICS_DIR/$ID.$IO.csv" ] && gzip -9c -- "$METRICS_DIR/$ID.$IO.csv" > "$BI/$ID.$IO.csv.gz"; then
        rm -f -- "$BI/$ID.$IO.csv"
      fi
    done
  fi
  if [ -f "$BUILD_TIMES_FILE" ]; then
    { head -n 1 -- "$BUILD_TIMES_FILE"; grep -- "^$ID," "$BUILD_TIMES_FILE" || true; } > "$BI/$ID.build-times.csv" || true
  fi
  return 0
}

build_all_images ()
{
  local -a TARGETS=( "${BUILD_TARGETS[@]}" )

  # Vor dem Fetch geoeffnet, damit auch ein Lauf erfasst wird, der schon dort
  # scheitert. RUN_UPTIME_BEGIN ist bewusst global: der EXIT-Trap braucht es
  # noch, wenn diese Funktion schon zurueckgekehrt ist.
  open_build_times_file "${#ALL_SITE_RELBRANCHES[@]}" "${#TARGETS[@]}"
  echo "Die Build-Zeiten werden angehaengt an: $BUILD_TIMES_FILE (Lauf-ID $BUILD_RUN_ID)"

  # Nach open_build_times_file, das BUILD_RUN_ID setzt, und vor allem Bauen.
  collector_start

  pushd "$GLUON_DIR" >/dev/null
  echo "Git-Fetch..."
  git fetch --all
  check_gluon_pin "${ALL_SITE_GLUON_BRANCHES[0]}"

  local UPTIME
  local -i site_index
  local -i target_index

  if (( WORKERS > 1 )); then
    # Golden tree sicherstellen, dann alle Targets parallel. prepare laeuft
    # dort nur, wenn der golden tree neu gebaut werden muss.
    build_parallel
  else

  # Der serielle Zweig baut direkt im Gluon-Baum - im Parallelbetrieb ist das
  # der golden tree. Mit Reset oder Clean wird er gleich umgebaut; bricht der
  # Lauf dabei ab, laege sonst ein halber Baum unter einem Fingerabdruck, der
  # "aktuell" behauptet, und der naechste Parallellauf nahme ihn ungeprueft
  # als lowerdir. Kommt zum Tragen, wenn space_check auf seriell zurueckfaellt.
  if [ "$MAKECLEAN" = true ] || [ "$GITRESET" = true ]; then
    rm -f -- "$GOLDEN_FP_FILE"
  fi

  # Den Gluon-Baum einmal vorbereiten, vor der ersten Domain. Alle Domains
  # werden dann gegen diesen Stand gebaut, ohne erneutes Zuruecksetzen oder
  # Patchen.
  run_prepare
  write_run_origin voll || true

  # Die Arbeitseinheit ist eine Domain x ein Target. BUILD_ORDER entscheidet
  # nur, in welcher Reihenfolge diese Einheiten drankommen, damit sich beide
  # Reihenfolgen mit den Zeiten in BUILD_TIMES_FILE vergleichen lassen.
  case "$BUILD_ORDER" in

    domain)
      echo "Build-Reihenfolge: alle Targets einer Domain, dann die naechste Domain."
      for (( site_index=0; site_index < ${#ALL_SITE_RELBRANCHES[@]}; site_index += 1 )); do
        # Nach einem make clean kompiliert die erste Domain alles neu - fuer den
        # Collector ist das "golden", nicht "build", sonst vermengte sich die
        # hochparallele Kompilierung mit den seriellen Imagebauten danach.
        if (( site_index == 0 )) && [ "$MAKECLEAN" = true ]; then BUILD_PHASE=golden; else BUILD_PHASE=build; fi
        for (( target_index=0; target_index < ${#TARGETS[@]}; target_index += 1 )); do
          run_build_step "$site_index" "$target_index"
        done
        # In dieser Reihenfolge ist die Domain hier fertig - alle ihre Targets
        # sind gebaut. Also gleich abschliessen, statt bis zum Ende des ganzen
        # Laufs zu warten: Manifest, Signatur und Site-Verzeichnis liegen dann
        # schon vor, waehrend die naechsten Domains noch bauen. Unter
        # BUILD_ORDER=target geht das nicht, dort ist eine Domain erst nach dem
        # letzten Target vollstaendig.
        run_finalize_step "$site_index"
      done
      ;;

    target)
      echo "Build-Reihenfolge: alle Domains eines Targets, dann das naechste Target."
      for (( target_index=0; target_index < ${#TARGETS[@]}; target_index += 1 )); do
        for (( site_index=0; site_index < ${#ALL_SITE_RELBRANCHES[@]}; site_index += 1 )); do
          # Hier kompiliert je Target die erste Domain, siehe oben.
          if (( site_index == 0 )) && [ "$MAKECLEAN" = true ]; then BUILD_PHASE=golden; else BUILD_PHASE=build; fi
          run_build_step "$site_index" "$target_index"
        done
      done
      ;;

    *)
      abort "Ungueltige BUILD_ORDER \"$BUILD_ORDER\". Gueltig sind: domain, target."
      ;;

  esac

  fi

  # Manifest, Signatur und Site-Kopie brauchen alle Targets einer Domain
  # gebaut, und das ist unter BUILD_ORDER=target erst der Fall, wenn alles
  # fertig ist.
  for (( site_index=0; site_index < ${#ALL_SITE_RELBRANCHES[@]}; site_index += 1 )); do
    run_finalize_step "$site_index"
  done

  read_uptime_as_integer
  # Die Gesamtzeit wird hier nicht festgehalten: den abschliessenden
  # run_end-Datensatz schreibt der EXIT-Trap, damit auch ein abgebrochener Lauf
  # einen bekommt.
  local ELAPSED_TIME_STR
  get_human_friendly_elapsed_time "$(( UPTIME - RUN_UPTIME_BEGIN ))"
  echo "Gesamte Build-Zeit mit BUILD_ORDER=$BUILD_ORDER: $ELAPSED_TIME_STR."
  local -i RUN_SECONDS=$(( UPTIME - RUN_UPTIME_BEGIN ))

  popd >/dev/null

  # Gebaut und abgeschlossen, der Lauf ist erfolgreich - seine Empfehlung gilt.
  status_clear
  collector_stop uebernehmen

  compress_build_logs

  # Der Lauf ist durch, die Zustandsdatei hat ihren Zweck erfuellt. Sie wird
  # geloescht, bevor das Verzeichnis seinen endgueltigen Namen bekommt: ein
  # images-<datum> mit .build-state darin saehe aus wie ein halber Lauf.
  rm -f "$SANDBOX_DIR/images/running/.build-state" "$SITE_SECONDS_FILE"
  rm -rf -- "$STATUS_DIR"

  # Ausgabe in images-<Zeitstempel> umbenennen
  mv "./images/running" "./images/images-$DATE_SUFFIX"

  echo "Images fertig gebaut:"
  echo "- Images: images-$DATE_SUFFIX"
  # Die Pakete sind mit dem Umbenennen oben schon mitgewandert, siehe
  # GLUON_PACKAGEDIR in build_make_args. (Die Meldung nannte hier frueher
  # "modules-<ts>/packages", obwohl das Verzeichnis images-<ts> heisst.)
  if [ -d "./images/images-$DATE_SUFFIX/packages" ]; then
    echo "- Pakete: images-$DATE_SUFFIX/packages"
  fi
  # opkg-Feeds je Gluon-Zweig und Release, siehe collect_opkg_feeds.
  local OPKG_DIR
  for OPKG_DIR in ./images/images-"$DATE_SUFFIX"/opkg-*/gluon-*; do
    [ -d "$OPKG_DIR" ] && echo "- opkg:   ${OPKG_DIR#./images/}"
  done

  write_buildinfo "./images/images-$DATE_SUFFIX"
  # Kasten auch nach buildinfo/; scheitert das Schreiben, bleibt er auf dem Schirm.
  print_run_summary "./images/images-$DATE_SUFFIX" "$RUN_SECONDS" \
    | { tee "./images/images-$DATE_SUFFIX/buildinfo/$BUILD_RUN_ID.summary.txt" 2>/dev/null || cat; }
  if (( ${#DEGRADIERT[@]} > 0 )); then
    fat_warning "Dieser Lauf lief NICHT wie konfiguriert:" "${DEGRADIERT[@]}"
  fi
}


declare -a ALL_SITE_RELBRANCHES=()
declare -a ALL_SITE_GLUON_BRANCHES=()
declare -a ALL_SITE_TEMPLATE_NAMES=()
declare -a ALL_SITE_CODES=()
declare -a ALL_SITE_DOMAIN_NRS=()
declare -a ALL_SITE_SITE_SMALLS=()
declare -a ALL_SITE_SITE_BIGS=()
declare -a ALL_SITE_FF_PREFIXS=()
declare -a ALL_SITE_META_PREFIXS=()
declare -a ALL_SITE_MESH_SSIDS=()
declare -a ALL_SITE_DOMAIN_NAMES=()
declare -a ALL_SITE_SUPERNODE_DEFAULTS=()
declare -a ALL_SITE_V4_PREFIXS=()
declare -a ALL_SITE_V6_PREFIXS=()
declare -a ALL_SITE_WIFICH_24S=()
declare -a ALL_SITE_WIFICH_5S=()
declare -a ALL_SITE_MAP_LATS=()
declare -a ALL_SITE_MAP_LONS=()
declare -a ALL_SITE_MAP_ZOOMS=()
declare -a ALL_SITE_DOMAIN_HASHS=()
declare -a ALL_SITE_META_NAMES=()
declare -a ALL_SITE_META_WEBSITES=()
declare -a ALL_SITE_MAP_WEBSITES=()
declare -a ALL_SITE_FWWEBSITE_HOSTS=()
declare -a ALL_SITE_FWWEBSITE_TLDS=()
declare -a ALL_SITE_OPKG_FQDNS=()
declare -a ALL_SITE_SUPERNODE_TLDS=()
declare -a ALL_SITE_DOMAIN_REGION_DES=()
declare -a ALL_SITE_DOMAIN_REGION_ENS=()
declare -a ALL_SITE_SETUP_SKIPS=()
declare -a ALL_SITE_KEY_FILE_SIGNS=()
declare -a ALL_SITE_KEY_FILE_SSHS=()
declare -a ALL_SITE_DOMAIN_LONGNAMES=()

# Jeder Template-Name, den die sites-Datei enthaelt, unabhaengig von der
# Auswahl. Dient dazu, Tippfehler in der Domain-Konfiguration zu erkennen.
declare -a ALL_TEMPLATE_NAMES_IN_FILE=()

parse_sites_file ()
{
  local FILENAME="$1"

  local LINE
  local COMPONENTS
  local -a SELECTED_LINES=()
  local -a SELECTED_TEMPLATES=()

  # Erster Durchgang: lesen und die ausgewaehlten Zeilen einsammeln. Ausgewertet
  # werden sie erst im zweiten Durchgang - dazwischen wird die Reihenfolge
  # festgelegt, und die kommt aus DOMAINS_INCLUDE und nicht aus dieser Datei.
  while read -r LINE; do

    if [ -z "$LINE" ] || [ "$(echo $LINE|cut -c1)" == "#" ] ; then
      continue
    fi

    IFS=$' \t'  read -r -a COMPONENTS <<< "$(echo $LINE|tr -s '\t')"

    if (( ${#COMPONENTS[@]} != 33 )); then
      abort "Syntaxfehler beim Auswerten dieser Zeile: $LINE"
    fi

    ALL_TEMPLATE_NAMES_IN_FILE+=( "${COMPONENTS[2]}" )

    # Domains, die die Domain-Konfiguration nicht auswaehlt, werden hier
    # uebersprungen, damit die parallelen ALL_SITE_*-Arrays sie gar nicht erst
    # enthalten. Eine Domain zu ueberspringen heisst nicht mehr, sie in dieser
    # Datei auszukommentieren.
    if ! domain_is_selected "${COMPONENTS[2]}"; then
      continue
    fi

    SELECTED_LINES+=( "$LINE" )
    SELECTED_TEMPLATES+=( "${COMPONENTS[2]}" )

  done < "$FILENAME"

  if (( ${#ALL_TEMPLATE_NAMES_IN_FILE[@]} == 0 )); then
    abort "Aus der sites-Datei liess sich keine Site lesen."
  fi

  check_domain_selection

  if (( ${#SELECTED_LINES[@]} == 0 )); then
    abort "Die Domain-Konfiguration waehlt keine der ${#ALL_TEMPLATE_NAMES_IN_FILE[@]} Domains in \"$FILENAME\" aus."
  fi

  # Die Bauabfolge steht in DOMAINS_INCLUDE. Vorher war es die Zeilenfolge der
  # Sites-Datei, und die ist nach ganz anderen Gesichtspunkten sortiert - wer
  # steuern wollte, welche Domain zuerst fertig wird, musste dort umsortieren.
  # "all" steht fuer alles noch nicht Genannte und behaelt dafuer die
  # Dateireihenfolge bei, damit ( all ) sich verhaelt wie bisher. Gemischt ist
  # ebenfalls sinnvoll: ( 21_dias all ) baut Dias zuerst, den Rest wie gehabt.
  local -a ORDER=()
  local -a TAKEN=()
  local ENTRY
  local i

  for (( i = 0; i < ${#SELECTED_LINES[@]}; i++ )); do
    TAKEN[$i]=false
  done

  for ENTRY in "${DOMAINS_INCLUDE[@]}"; do
    for (( i = 0; i < ${#SELECTED_LINES[@]}; i++ )); do
      if [[ ${TAKEN[$i]} == true ]]; then
        continue
      fi
      if [[ $ENTRY == all || $ENTRY == "${SELECTED_TEMPLATES[$i]}" ]]; then
        ORDER+=( "$i" )
        TAKEN[$i]=true
      fi
    done
  done

  # Sicherheitsnetz. Hier darf nichts uebrig bleiben - ausgewaehlt wurde eine
  # Zeile ja nur, weil DOMAINS_INCLUDE sie nennt. Bliebe doch etwas liegen,
  # wird es angehaengt statt still weggelassen.
  for (( i = 0; i < ${#SELECTED_LINES[@]}; i++ )); do
    if [[ ${TAKEN[$i]} != true ]]; then
      ORDER+=( "$i" )
    fi
  done

  # Zweiter Durchgang: in der festgelegten Reihenfolge auswerten.
  for i in "${ORDER[@]}"; do

    IFS=$' \t'  read -r -a COMPONENTS <<< "$(echo ${SELECTED_LINES[$i]}|tr -s '\t')"

    ALL_SITE_RELBRANCHES+=( "${COMPONENTS[0]}" )
    ALL_SITE_GLUON_BRANCHES+=( "${COMPONENTS[1]}" )
    ALL_SITE_TEMPLATE_NAMES+=( "${COMPONENTS[2]}" )
    ALL_SITE_CODES+=( "${COMPONENTS[3]}" )
    ALL_SITE_DOMAIN_NRS+=( "${COMPONENTS[4]}" )
    ALL_SITE_SITE_SMALLS+=( "${COMPONENTS[5]}" )
    ALL_SITE_SITE_BIGS+=( "${COMPONENTS[6]}" )
    ALL_SITE_FF_PREFIXS+=( "${COMPONENTS[7]}" )
    ALL_SITE_META_PREFIXS+=( "${COMPONENTS[8]}" )
    ALL_SITE_MESH_SSIDS+=( "${COMPONENTS[9]}" )
    ALL_SITE_DOMAIN_NAMES+=( "${COMPONENTS[10]}" )
    ALL_SITE_SUPERNODE_DEFAULTS+=( "${COMPONENTS[11]}" )
    ALL_SITE_V4_PREFIXS+=( "${COMPONENTS[12]}" )
    ALL_SITE_V6_PREFIXS+=( "${COMPONENTS[13]}" )
    ALL_SITE_WIFICH_24S+=( "${COMPONENTS[14]}" )
    ALL_SITE_WIFICH_5S+=( "${COMPONENTS[15]}" )
    ALL_SITE_MAP_LATS+=( "${COMPONENTS[16]}" )
    ALL_SITE_MAP_LONS+=( "${COMPONENTS[17]}" )
    ALL_SITE_MAP_ZOOMS+=( "${COMPONENTS[18]}" )
    ALL_SITE_DOMAIN_HASHS+=( "${COMPONENTS[19]}" )
    ALL_SITE_META_NAMES+=( "${COMPONENTS[20]}" )
    ALL_SITE_META_WEBSITES+=( "${COMPONENTS[21]}" )
    ALL_SITE_MAP_WEBSITES+=( "${COMPONENTS[22]}" )
    ALL_SITE_FWWEBSITE_HOSTS+=( "${COMPONENTS[23]}" )
    ALL_SITE_FWWEBSITE_TLDS+=( "${COMPONENTS[24]}" )
    ALL_SITE_OPKG_FQDNS+=( "${COMPONENTS[25]}" )
    ALL_SITE_SUPERNODE_TLDS+=( "${COMPONENTS[26]}" )
    ALL_SITE_DOMAIN_REGION_DES+=( "${COMPONENTS[27]}" )
    ALL_SITE_DOMAIN_REGION_ENS+=( "${COMPONENTS[28]}" )
    ALL_SITE_SETUP_SKIPS+=( "${COMPONENTS[29]}" )
    ALL_SITE_KEY_FILE_SIGNS+=( "${COMPONENTS[30]}" )
    ALL_SITE_KEY_FILE_SSHS+=( "${COMPONENTS[31]}" )
    ALL_SITE_DOMAIN_LONGNAMES+=( "${COMPONENTS[32]}" )

  done

  echo "Baue ${#ALL_SITE_RELBRANCHES[@]} von ${#ALL_TEMPLATE_NAMES_IN_FILE[@]} Domains aus \"$FILENAME\"."
  echo "Build-Reihenfolge: ${ALL_SITE_TEMPLATE_NAMES[*]}"
}


# Sagt, was in einem liegengebliebenen Lauf steckt. Wird sowohl vor dem
# Wegwerfen (--restart) als auch beim Abbruch ohne Option aufgerufen: in beiden
# Faellen will man wissen, wieviel Arbeit da liegt, bevor man entscheidet.
report_discarded_run ()
{
  local RUNNING_DIR="$1"
  local ZUSTAND="$RUNNING_DIR/.build-state"

  if [ ! -f "$ZUSTAND" ]; then
    echo "Es liegt ein \"$RUNNING_DIR\" ohne Zustandsdatei herum (von einem aelteren build.sh)."
    return
  fi

  local -i FERTIGE_BAUTEN FERTIGE_DOMAINS
  FERTIGE_BAUTEN="$(  grep -c "^build	"    "$ZUSTAND" || true )"
  FERTIGE_DOMAINS="$( grep -c "^finalize	" "$ZUSTAND" || true )"

  echo "In \"$RUNNING_DIR\" liegt noch ein frueherer Lauf:"
  echo "  Gestartet:    $(sed -n 's/^started=//p' "$ZUSTAND")"
  echo "  Release:      $(sed -n 's/^sbranch=//p' "$ZUSTAND")"
  echo "  Erledigt:     $FERTIGE_BAUTEN Einheiten Domain x Target, $FERTIGE_DOMAINS Domains abgeschlossen"
}


# --------------------------------------------------------------------------
# Entscheidet, ob dieser Lauf neu anfaengt oder einen abgebrochenen fortsetzt.
#
# Muss vor generate_all_site_configs stehen: SBRANCH wird dort in die
# site.conf hineingeschrieben, ein spaeter uebernommener kaeme zu spaet.
prepare_run_state ()
{
  local RUNNING_DIR="$SANDBOX_DIR/images/running"

  if [ "$RESUME" = true ] && [ "$RESTART" = true ]; then
    abort "--resume und --restart widersprechen sich: das eine setzt den abgebrochenen Lauf fort, das andere wirft ihn weg."
  fi

  # --resume-if-unchanged (fuer scripts/bau): fortsetzen, wenn die Eingaben
  # gleich geblieben sind, sonst neu anfangen. Ein Resume mit geaenderten
  # Eingaben ginge ohnehin nicht, und wer vorher gepullt hat, will den neuen
  # Stand bauen.
  if [ "$RESUME_IF_UNCHANGED" = true ] && [ "$RESUME" != true ] && [ "$RESTART" != true ]; then
    if [ -d "$RUNNING_DIR" ]; then
      if [ -f "$RUNNING_DIR/.build-state" ] \
         && [ "$(sed -n 's/^fingerprint=//p' "$RUNNING_DIR/.build-state")" = "$(build_fingerprint)" ]; then
        echo "Liegengebliebener Lauf mit unveraenderten Eingaben: wird fortgesetzt (--resume-if-unchanged)."
        RESUME=true
      else
        echo "Liegengebliebener Lauf, aber die Eingaben haben sich geaendert (oder er hat keine Zustandsdatei): fange neu an (--resume-if-unchanged)."
        [ -f "$RUNNING_DIR/.build-state" ] && explain_fingerprint_change "$RUNNING_DIR/.build-fingerprint"
        RESTART=true
      fi
    fi
  fi

  if [ "$RESUME" = true ]; then
    if [ ! -d "$RUNNING_DIR" ]; then
      abort "--resume angegeben, aber \"$RUNNING_DIR\" gibt es nicht. Es gibt keinen abgebrochenen Lauf zum Fortsetzen; ohne --resume faengt build.sh neu an."
    fi
    state_resume
    return
  fi

  if [ "$RESTART" = true ]; then
    if [ -d "$RUNNING_DIR" ]; then
      # Sagen, was weggeworfen wird, bevor es weg ist. Ein Lauf, der schon
      # zwanzig Domains fertig hatte, ist mehrere Stunden Arbeit - wer sich in
      # der Option vergreift, soll das im Log wiederfinden.
      report_discarded_run "$RUNNING_DIR"
      echo "Entferne \"$RUNNING_DIR\" und fange neu an (--restart)."
      rm -rf -- "$RUNNING_DIR"
    else
      echo "--restart angegeben, aber es liegt kein Lauf herum; fange trotzdem neu an."
    fi
    state_init
    return
  fi

  if [ -d "$RUNNING_DIR" ]; then
    report_discarded_run "$RUNNING_DIR"
    abort "\"$RUNNING_DIR\" ist noch da, ein frueherer Lauf ist also nicht durchgelaufen. Mit --resume fortsetzen, mit --restart wegwerfen oder das Verzeichnis von Hand entfernen. (Hineinzubauen kommt nicht in Frage: am Ende wuerde alles darin zusammen umbenannt, und Images zweier Laeufe mit verschiedenen Release-Strings laegen unter einem Manifest.)"
  fi

  state_init
}


# --detach: den Lauf abgekoppelt von der eigenen Terminalsitzung starten und
# gleich wieder verbinden. Ersetzt long-server-task.sh, das zwar protokollierte,
# aber nicht gegen SIGHUP schuetzte: Zwei Anlaeufe des Release-Laufs
# 26091920sta starben so mit der SSH-Sitzung (19. und 20.09.2026).
#
# Bevorzugt tmux, sonst screen, sonst setsid + nohup mit Log-Datei. Die
# Sitzung heisst nach dem Verzeichnis, damit zwei Baeume auf einem Host sich
# nicht in die Quere kommen; nach dem Ende des Laufs bleibt sie offen, damit
# Zusammenfassung oder Fehlermeldung lesbar bleiben. Laeuft build.sh schon in
# tmux oder screen, schuetzt die Sitzung bereits: dann baut es direkt weiter.
detach_build ()
{
  if [ -n "${TMUX-}" ] || [ -n "${STY-}" ]; then
    echo "--detach: build.sh laeuft schon in einer tmux- oder screen-Sitzung, der Bau startet direkt hier."
    return 0
  fi

  local SESSION CMD INNER
  SESSION="build-$(printf '%s' "$(basename -- "$SANDBOX_DIR")" | tr -c 'A-Za-z0-9_-' '_')"
  printf -v CMD '%q ' "$BUILD_SH" "$@"
  CMD="${CMD% }"
  INNER="$CMD; RC=\$?; echo; echo \"build.sh beendet, Exit-Code \$RC. Die Sitzung bleibt offen, schliessen mit exit.\"; exec \"\${SHELL:-/bin/bash}\""

  local INTERAKTIV=false
  if [ -t 0 ] && [ -t 1 ]; then INTERAKTIV=true; fi

  if command -v tmux >/dev/null 2>&1; then
    if tmux has-session -t "=$SESSION" 2>/dev/null; then
      abort "Es gibt schon eine tmux-Sitzung \"$SESSION\" - laeuft dort noch ein Bau? Nachsehen: tmux attach -t $SESSION"
    fi
    tmux new-session -d -s "$SESSION" -c "$SANDBOX_DIR" "$INNER" \
      || abort "tmux konnte die Sitzung \"$SESSION\" nicht anlegen."
    echo "Bau laeuft in der tmux-Sitzung \"$SESSION\". Loesen mit Strg-b d, wieder verbinden mit: tmux attach -t $SESSION"
    if [ "$INTERAKTIV" = true ]; then exec tmux attach -t "=$SESSION"; fi
    exit 0
  fi

  if command -v screen >/dev/null 2>&1; then
    if screen -list 2>/dev/null | grep -q "[.]$SESSION[[:space:]]"; then
      abort "Es gibt schon eine screen-Sitzung \"$SESSION\" - laeuft dort noch ein Bau? Nachsehen: screen -r $SESSION"
    fi
    ( cd "$SANDBOX_DIR" && screen -dmS "$SESSION" bash -c "$INNER" ) \
      || abort "screen konnte die Sitzung \"$SESSION\" nicht anlegen."
    echo "Bau laeuft in der screen-Sitzung \"$SESSION\". Loesen mit Strg-a d, wieder verbinden mit: screen -r $SESSION"
    if [ "$INTERAKTIV" = true ]; then exec screen -r "$SESSION"; fi
    exit 0
  fi

  local LOG="$SANDBOX_DIR/detached.log" PID
  ( cd "$SANDBOX_DIR" && exec setsid nohup "$BUILD_SH" "$@" >"$LOG" 2>&1 </dev/null ) &
  PID=$!
  echo "Weder tmux noch screen gefunden: Bau laeuft abgekoppelt (setsid), PID $PID, Ausgabe in $LOG."
  if [ "$INTERAKTIV" = true ]; then
    echo "Anzeige des Logs; Strg-C beendet nur die Anzeige, nicht den Bau."
    sleep 1
    exec tail -n +1 --pid="$PID" -f "$LOG"
  fi
  exit 0
}


# ----------- Einstieg -----------

# Optionen von den Stellungsargumenten trennen, damit --resume vor wie hinter
# den drei Konfigurationsdateien stehen darf.
RESUME=false
RESTART=false
RESUME_IF_UNCHANGED=false
DETACH=false
# --force: seriell bauen, obwohl WORKERS > 1 gewollt war und der Parallelbetrieb
# nicht geht. Ohne bricht der Lauf dann ab, siehe parallel_fallback.
FORCE=false
# Intern: build.sh startet sich im Parallelbetrieb selbst als Worker fuer ein
# Target, siehe start_worker. Nicht fuer den Aufruf von Hand gedacht.
WORKER_TARGET=""

declare -a POSITIONAL_ARGS=()
# Alle Argumente ausser --detach, fuer den Neustart in der abgekoppelten
# Sitzung (detach_build).
declare -a ARGS_OHNE_DETACH=()
for ARG in "$@"; do
  [ "$ARG" = "--detach" ] || ARGS_OHNE_DETACH+=( "$ARG" )
  case "$ARG" in
    --detach)   DETACH=true ;;
    --resume)   RESUME=true ;;
    --restart)  RESTART=true ;;
    --resume-if-unchanged) RESUME_IF_UNCHANGED=true ;;
    --force)    FORCE=true ;;
    --worker=*) WORKER_TARGET="${ARG#--worker=}" ;;
    *)          POSITIONAL_ARGS+=( "$ARG" ) ;;
  esac
done
set -- ${POSITIONAL_ARGS[@]+"${POSITIONAL_ARGS[@]}"}

if (( $# < 3 )); then
  echo "Aufruf: build.sh <build.conf> <targets.conf> <domains.conf> [target1] [target2] [...]"
  echo
  echo "  build.conf    wie gebaut wird: Version, Aufraeumen, Parallelbetrieb,"
  echo "                Build-Reihenfolge, Gluon-Optionen. Einstellungen in"
  echo "                build.local.conf, falls vorhanden, ueberschreiben sie."
  echo "  targets.conf  welche Hardware gebaut wird: GLUON_TARGETS."
  echo "  domains.conf  welche Domains gebaut werden: SITES_FILE sowie"
  echo "                DOMAINS_INCLUDE und DOMAINS_EXCLUDE."
  echo
  echo "Targets hinter den drei Dateien ueberschreiben GLUON_TARGETS und sind fuer"
  echo "einzelne Testbuilds gedacht."
  echo
  echo "  --resume      Setzt einen abgebrochenen Lauf fort: baut nur, was noch"
  echo "                fehlt, und behaelt Release-String und Ausgabeverzeichnis"
  echo "                dieses Laufs. Einen abgebrochenen Lauf erkennt build.sh"
  echo "                an einem liegengebliebenen Verzeichnis images/running."
  echo "  --restart     Wirft einen liegengebliebenen Lauf weg und faengt von vorn"
  echo "                an: images/running wird entfernt, Release-String und"
  echo "                Ausgabeverzeichnis werden neu gebildet. Was der alte Lauf"
  echo "                schon gebaut hatte, wird vor dem Loeschen gemeldet."
  echo "  --resume-if-unchanged"
  echo "                Setzt einen liegengebliebenen Lauf fort, wenn seine"
  echo "                Eingaben unveraendert sind, wirft ihn sonst weg und faengt"
  echo "                neu an. Ohne liegengebliebenen Lauf startet build.sh"
  echo "                einfach. Benutzt von scripts/bau."
  echo "  --force       Baut seriell, wenn WORKERS > 1 gewollt war (auch ueber"
  echo "                WORKERS=auto), der Parallelbetrieb hier aber nicht geht"
  echo "                (Voraussetzungen fehlen, zu wenig Plattenplatz). Ohne"
  echo "                --force bricht ein solcher Lauf gleich zu Beginn ab."
  echo "                WORKERS=1 braucht kein --force."
  echo
  echo "  --detach      Startet den Bau abgekoppelt von dieser Terminalsitzung,"
  echo "                in einer tmux-Sitzung, benannt nach dem Verzeichnis"
  echo "                (sonst screen, sonst setsid mit detached.log), und"
  echo "                verbindet sich gleich damit. Loesen mit Strg-b d; die"
  echo "                Sitzung bleibt nach dem Ende des Baus offen. Innerhalb"
  echo "                von tmux oder screen baut build.sh direkt."
  echo
  echo "Beispiel: ../ParallelBuildsystem/build.sh --detach build.conf targets.conf domains.conf"
  exit 0
fi

# Zwei Verzeichnisse: das des Buildsystems (build.sh, esign, scripts/, tests/)
# und das Arbeitsverzeichnis, aus dem build.sh aufgerufen wird. Das ist die
# Konfiguration einer Community (templates/, patches/, buildkeys/, die
# Konfigurations- und Sites-Dateien); dort entstehen auch gluon/, images/,
# assembled/ und die Metriken.
BUILDSYS_DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" && pwd )"
SANDBOX_DIR="$PWD"

# Optionale lokale Patch-Repos des Build-Hosts, nicht in Git (wie
# build.local.conf): patchrepos.local im Arbeitsverzeichnis, gleiche Form wie
# die Pin-Datei patchrepos der Site, ergaenzt PATCHREPOS. prepare.sh liest sie
# zusaetzlich, Herkunft und Fingerabdruck des golden tree beruecksichtigen sie.
if [ -f "$SANDBOX_DIR/patchrepos.local" ]; then
  export PATCHREPOS_LOCAL_FILE="$SANDBOX_DIR/patchrepos.local"
else
  unset PATCHREPOS_LOCAL_FILE
fi

# Die Datei, die gerade laeuft. Ein Worker muss genau diese starten und nicht
# stur "build.sh": laeuft eine Kopie oder eine umbenannte Fassung, bekaeme er
# sonst eine andere Version - im schlimmsten Fall eine ohne --worker.
BUILD_SH="$BUILDSYS_DIR/$(basename -- "${BASH_SOURCE[0]}")"

# Bauzeit je Domain, eine Zeile "<template>/<site_code><TAB><sekunden>" je
# erledigtem Bauschritt. Schluessel mit Template, weil key- und nokeys-Variante
# denselben site_code tragen.
#
# Eine Datei statt eines Arrays: im Parallelbetrieb ist jeder Worker ein
# eigener Prozess, und dessen Array saehe der Hauptprozess, der
# write_build_info ausfuehrt, nie. Das Anhaengen einer kurzen Zeile ist
# atomar (O_APPEND, unter PIPE_BUF), mehrere Worker koennen gleichzeitig
# schreiben.
SITE_SECONDS_FILE="$SANDBOX_DIR/images/running/.site-seconds"

# Arbeitsverzeichnisse der Worker-Overlays: je Worker lower (Bind-Mount des
# golden tree), upper (was der Worker schreibt) und work (fuer overlayfs).
# Neben dem Gluon-Baum, nicht darin - sonst saehe jedes Overlay die anderen als
# Teil seines lowerdir.
OVL_DIR="$SANDBOX_DIR/.overlays"

# Fingerabdruck des golden tree, siehe golden_fingerprint. Geschrieben erst,
# wenn der golden tree vollstaendig gebaut ist - ein abgebrochener Aufbau
# hinterlaesst also keinen, und der naechste Lauf baut ihn neu.
GOLDEN_FP_FILE="$OVL_DIR/golden.fingerprint"

# Statusdateien der Prozesse dieses Laufs, siehe status_set. Im Laufverzeichnis,
# wie .build-state; vor dem Umbenennen weggeraeumt.
STATUS_DIR="$SANDBOX_DIR/images/running/.status"

# Phase fuer run_build_step: "build", im Aufbau des golden tree "golden". Als
# Variable statt als Argument, weil run_build_step an mehreren Stellen gerufen
# wird und nur build_parallel den Unterschied kennt.
BUILD_PHASE="build"

# Metriken der Laeufe, samt der Empfehlung fuer den naechsten. Ausserhalb von
# images/, damit sie Laeufe ueberdauern: der naechste Lauf soll die Empfehlung
# des letzten lesen koennen.
METRICS_DIR="$SANDBOX_DIR/metrics"
COLLECTOR_PID=""

# Laufende Worker, PID -> Target. Global statt lokal in run_parallel, damit der
# EXIT-Trap sie bei einem Abbruch des Hauptprozesses beenden kann.
declare -A WORKER_LAUFEND=()

# Fuer build-info.txt und herkunft.txt: Startzeitpunkt und Aufruf festhalten.
# Aus ARGS_OHNE_DETACH, nicht aus "$@": das enthaelt nach dem "set --" oben
# nur noch die Stellungsargumente, --resume, --restart und --force fehlten.
# --detach fehlt bewusst, der abgekoppelte Lauf startet ohne.
BUILD_START_EPOCH="$(date +%s)"
printf -v BUILD_COMMAND_LINE "%q " "$0" ${ARGS_OHNE_DETACH[@]+"${ARGS_OHNE_DETACH[@]}"}
BUILD_COMMAND_LINE="${BUILD_COMMAND_LINE% }"

# build.sh laeuft im Konfigurationsverzeichnis einer Community und findet dort
# alles ueber relative Pfade ("templates/...", "assembled/...",
# "buildkeys/..."). Gleich klar zu sagen, dass das aktuelle Verzeichnis keines
# ist, ist besser, als spaeter mit einem raetselhaften "cp: cannot stat
# 'templates/...'" zu scheitern.
if [ ! -d "$SANDBOX_DIR/templates" ] || [ ! -d "$SANDBOX_DIR/patches" ]; then
  abort "build.sh muss aus einem Konfigurationsverzeichnis gestartet werden (einem mit templates/ und patches/, etwa einem Clone von Neanderfunk/FirmwareConfigs; examples/ allein genuegt nicht), das aktuelle ist $PWD. Von dort als <Pfad-zum-ParallelBuildsystem>/build.sh aufrufen."
fi

# Vor --detach und bevor irgendetwas geschrieben wird. Die Worker starten aus
# dem geprueften Hauptprozess.
if [ -z "$WORKER_TARGET" ]; then
  BENUTZER_MANGEL="$(build_user_problem)"
  [ -z "$BENUTZER_MANGEL" ] || abort "$BENUTZER_MANGEL"
fi

if [ "$DETACH" = true ] && [ -z "$WORKER_TARGET" ]; then
  detach_build ${ARGS_OHNE_DETACH[@]+"${ARGS_OHNE_DETACH[@]}"}
fi

# Wo der letzte Lauf gestartet wurde, fuer scripts/build-top ohne --dir. Nur
# ein Hinweis: scheitert das Schreiben, laeuft der Bau trotzdem.
if [ -z "$WORKER_TARGET" ]; then
  printf '%s\n' "$SANDBOX_DIR" > "$BUILDSYS_DIR/.last-config-dir" 2>/dev/null || true
fi

# Der Bau fragt nie etwas: Wollte ein Werkzeug doch von der Tastatur lesen
# (etwa esign ohne Schluessel), scheitert es sofort, statt den Lauf
# stundenlang auf eine Eingabe warten zu lassen. Die Worker erben das.
exec </dev/null

# Die drei Pfade werden sofort absolut gemacht: der Bau laeuft mit dem
# Gluon-Verzeichnis als Arbeitsverzeichnis, ein relativer Pfad liesse sich also
# nicht mehr aufloesen, sobald finalize_site die Konfiguration neben die Images
# kopiert.
BUILD_CONF_FILE="$(to_absolute_path "$1")"
TARGETS_CONF_FILE="$(to_absolute_path "$2")"
DOMAINS_CONF_FILE="$(to_absolute_path "$3")"
shift 3

load_build_config   "$BUILD_CONF_FILE"
load_targets_config "$TARGETS_CONF_FILE"
load_domains_config "$DOMAINS_CONF_FILE"

resolve_workers

# Im Parallelbetrieb baut jeder Worker ein Target ueber alle Domains - die
# Reihenfolge ist also immer targetweise, BUILD_ORDER aus der Konfiguration
# gilt dort nicht. Fuer Hauptprozess UND Worker gesetzt, damit ihre Zeilen in
# BUILD_TIMES_FILE einheitlich als "parallel" erscheinen; sonst stuenden die
# Worker, die build.conf selbst lesen, unter "domain".
# Die konfigurierte Reihenfolge merken: faellt space_check spaeter auf den
# seriellen Betrieb zurueck, gilt wieder sie.
BUILD_ORDER_KONFIG="$BUILD_ORDER"
if (( WORKERS > 1 )); then
  BUILD_ORDER="parallel"
fi

# Worker: nur das Noetigste und dann das eine Target bauen. Alles, was einmal
# je Lauf geschieht - Vorabpruefung, Site-Pruefung, SBRANCH berechnen,
# assembled/ erzeugen, Zustand anlegen -, hat der Hauptprozess schon getan.
# Insbesondere darf der Worker assembled/ nicht neu erzeugen: das raeumt mit
# rm -rf auf, waehrend andere Worker daraus lesen.
if [ -n "$WORKER_TARGET" ]; then
  state_attach
  detect_timestamp_awk
  sanitize_path
  parse_sites_file "$SITES_FILE"
  resolve_targets "$@"
  GLUON_DIR="$SANDBOX_DIR/gluon"
  worker_run "$WORKER_TARGET"
  exit 0
fi

# Nach den Konfigurationsdateien, weil die Pruefung von deren Werten abhaengt
# (SIGNKEY_FILE), und vor allem anderen, damit ein Mangel nichts mehr kostet.
preflight_check
ensure_gluon_tree

# Syntaxcheck der Lua-Dateien in den Templates, dauert zwei Sekunden. Ein
# Tippfehler in der site.conf faellt damit hier auf und nicht erst nach
# "make update" - Gluons eigene, semantische Pruefung (CheckSite) laeuft erst
# dort. "--optional": fehlt auf dem Host ein Lua, wird gewarnt statt
# abgebrochen.
"$BUILDSYS_DIR/tests/check-site-conf.sh" --optional

detect_timestamp_awk

sanitize_path

determine_sbranch "$SITES_FILE"

parse_sites_file "$SITES_FILE"

# Vor prepare_run_state: ein --restart raeumt dort den alten Lauf weg, ein
# Name, der nicht gebaut werden darf, soll vorher auffallen.
release_name_check "$@"

# Vor prepare_run_state, denn beides geht in den Fingerabdruck des Laufs ein.
resolve_targets "$@"

DATE_SUFFIX="$(date "$DATE_SUFFIX_FORMAT")"

prepare_run_state

# Nach prepare_run_state: erst jetzt sind Domains und Targets bekannt, ein
# --restart hat den alten Lauf schon weggeraeumt, und ein --resume weiss aus
# der Zustandsdatei, was fertig ist.
space_check
announce_run_scope

generate_all_site_configs

GLUON_DIR="$SANDBOX_DIR/gluon"

# Gleich sichtbar, welche Pins dieser Lauf baut (siehe write_run_origin).
write_run_origin soll || true

build_all_images
