# build.sh – Arbeitsweise, Optionen, Parallelbetrieb

Entstanden im September 2026 unter Gluon v2023.2.x, seitdem fortgeschrieben; im
Einsatz für Gluon v2025.1.x mit Multidomain-Firmware. Messwerte von unserem
Bauhost und einem lokalen Messplatz, siehe Abschnitt 8; die Messungen dort
stammen zum Teil noch aus der Single-Domain-Zeit (86 Bauzeilen).

---

## 1. Überblick

- Baut Gluon-Firmware für viele Domains aus **einem** Gluon-Baum (`gluon/`).
- Arbeitseinheit: **eine Domain × ein Target** (`make GLUON_TARGET=…` mit der
  Site-Konfiguration dieser Domain).
- Pro Domain danach ein **Abschluss** (finalize): Manifest, Signatur,
  Site-Verzeichnis, Herkunftsdatei.
- Ergebnis eines Laufs: `images/images-<epoch>/`, bis dahin `images/running/`.
- Ein Lauf ist **fortsetzbar** (`--resume`), der Fortschritt steht in einer
  Zustandsdatei.
- Optional **parallel** über mehrere Targets gleichzeitig (`WORKERS` ≥ 2),
  rootless über User-Namespaces und Kernel-overlayfs.

---

## 2. Aufruf und Optionen

```
<buildsystem>/build.sh <build.conf> <targets.conf> <domains.conf> [target …] [--resume | --restart | --resume-if-unchanged] [--force] [--detach]
```

| Teil | Bedeutung |
|---|---|
| `build.conf` | *wie* gebaut wird: Version, Aufräumen, Parallelität, Gluon-Optionen |
| `targets.conf` | *welche Hardware*: `GLUON_TARGETS` |
| `domains.conf` | *welche Domains*: `SITES_FILE`, `DOMAINS_INCLUDE`, `DOMAINS_EXCLUDE` |
| `[target …]` | überschreibt `GLUON_TARGETS`, für einzelne Testbauten; jedes muss in `targets.conf` stehen (aktiv oder mit `-`), sonst sofort Abbruch |
| `--resume` | abgebrochenen Lauf fortsetzen: nur Fehlendes bauen, Release-String und Ausgabeverzeichnis bleiben |
| `--restart` | übrig gebliebenen Lauf verwerfen (`images/running` löschen) und neu anfangen |
| `--resume-if-unchanged` | übrig gebliebenen Lauf fortsetzen, wenn seine Eingaben (Fingerabdruck, 5) gleich sind, sonst verwerfen und neu anfangen; ohne Rest einfach starten. So startet `scripts/bau`. |
| `--force` | seriell bauen, obwohl `WORKERS` > 1 gewollt war und der Parallelbetrieb nicht geht (siehe 7.7, 7.9); ohne → Abbruch am Anfang |
| `--detach` | abgekoppelt in einer tmux-Sitzung laufen und gleich verbinden, siehe unten |
| *(ohne `--resume`, `--restart`, `--resume-if-unchanged`)* | liegt noch ein `images/running` herum → Abbruch mit Hinweis |
| `--worker=<target>` | intern, startet sich build.sh im Parallelbetrieb selbst; nicht von Hand |

- `--resume` und `--restart` zusammen → Abbruch.
- Optionen dürfen vor oder hinter den drei Dateien stehen.
- Läuft im **Konfigurationsverzeichnis** einer Community (dem mit `templates/`
  und `patches/`, etwa ein Klon von Neanderfunk/FirmwareConfigs), aufgerufen
  mit dem Pfad zu diesem Repo, z. B. `../ParallelBuildsystem/build.sh`. Dort
  entstehen `gluon/`, `images/`, `assembled/` und die Metriken; aus diesem
  Repo kommen nur `build.sh`, `esign`, `scripts/` und `tests/`. Fehlen
  `templates/` oder `patches/` im aktuellen Verzeichnis → Abbruch.
- Ein Lauf dauert Stunden und darf nicht an der SSH-Sitzung hängen, wenn die
  Verbindung unsicher ist. Dafür gibt es `--detach`: build.sh startet sich in einer tmux-Sitzung
  `build-<verzeichnis>` neu (ohne tmux in screen, ohne beides per `setsid`
  mit Ausgabe in `detached.log`) und verbindet sofort. Lösen mit Strg-b d,
  wieder verbinden mit `tmux attach -t build-<verzeichnis>`. Nach dem Ende
  bleibt die Sitzung offen und zeigt den Exit-Code. Läuft build.sh schon in
  tmux oder screen, baut es direkt. Gibt es die Sitzung schon, bricht es ab.

  ```
  ../ParallelBuildsystem/build.sh --detach build.conf targets.conf domains.conf
  ```

  Ein `&` am Ende hilft nicht: Der Prozess bleibt Kind der Shell und stirbt
  mit ihr (SIGHUP). So endeten die ersten beiden Anläufe von 26091920sta.
  Das frühere `long-server-task.sh` schützte davor ebenfalls nicht und ist
  entfallen. Bei stabiler Verbindung lieber ohne tmux im Vordergrund: Laufen
  zwei Bäume gleichzeitig, trifft ein `tmux kill-session` sonst leicht den
  falschen Lauf.
- build.sh liest nie von der Tastatur (stdin ist `/dev/null`): Ein Werkzeug,
  das doch etwas fragen will, scheitert sofort, statt den Lauf anzuhalten.

Beispiele:

| Zweck | Aufruf |
|---|---|
| Volllauf stable | `../ParallelBuildsystem/build.sh build.conf targets.conf domains.conf` |
| eigene Auswahl (Test, Turnaround) | `../ParallelBuildsystem/build.sh build.conf targets.conf domains-test.local.conf` |
| nur ein Target | `../ParallelBuildsystem/build.sh build.conf targets.conf domains.conf ramips-mt7621` |
| nach Abbruch weiter | `../ParallelBuildsystem/build.sh build.conf targets.conf domains.conf --resume` |
| alten Rest wegwerfen | `../ParallelBuildsystem/build.sh build.conf targets.conf domains.conf --restart` |

### scripts/bau

```
<buildsystem>/scripts/bau broken|stable [<linie>] [--targets <datei>] [--ohne-pull] [--neu]
<buildsystem>/scripts/bau sackgasse [--ohne-pull]
```

`scripts/bau` startet die Läufe von Neanderfunk und ist auf dessen
Verzeichnisse zugeschnitten. Andere Communities rufen `build.sh` direkt auf.

Es startet einen Lauf mit einem Aufruf, im Vordergrund des eigenen Fensters
(Strg-C bricht genau diesen Lauf ab):

1. Läuft im Baum schon ein Bau (`build.sh` mit diesem Arbeitsverzeichnis,
   bei der Sackgasse `build.lock`), bricht es ab, ohne etwas anzufassen.
   Gepullt wird auch dann nicht, wenn irgendwo auf dem Host `build.sh`
   läuft: bash liest ein laufendes Skript stückweise, ein Pull, der
   `build.sh` ändert, brächte den Lauf durcheinander.
2. Lokale Änderungen an versionierten Dateien → Abbruch.
3. `git pull --ff-only` im Konfigurations-Checkout und im Buildsystem, danach
   Vergleich mit `git ls-remote`: Steht HEAD nicht auf dem Stand des
   Servers, wird nicht gebaut.
4. Zeigt Konfigurations- und Buildsystem-Commit und den Feed-Pin, dann
   `build.sh --resume-if-unchanged` (mit `--neu`: `--restart`).

`broken` und `stable` bauen den Multidomain-Baum mit `domains-multi-bro.conf`
bzw. `domains-multi.conf`, `sackgasse` den Baum für Altgeräte (Gluon 2021.x) mit
`scripts/build-local.sh --alle` (SBRANCH `<JJMMTTHH>sg`, oder `SBRANCH=`
davor). `<linie>` wählt den Multidomain-Baum, `2025.1` (Vorgabe) oder
`2026.1`; steht er nicht auf dem Zweig `v<linie>.x`, bricht bau ab.
`--targets` nimmt eine andere Auswahl aus dem Konfigurations-Checkout, etwa
für einen Probebau mit wenigen Targets. Test: `tests/bau.sh`. Die Verzeichnisse stehen im Skript (`BAU_MULTI_DIR`,
`BAU_SACKGASSE_DIR`). Welche Pins der Lauf baut, steht gleich nach dem Start
in `images/running/buildinfo/herkunft.txt` (6).

---

## 3. Konfiguration

### 3.1 Ladereihenfolge

1. Vorgaben in build.sh (`set_config_defaults`)
2. `build.conf`
3. `build.local.conf` – optional, gitignored, maschinenabhängig (z. B.
   `WORKERS`, `MAKECLEAN=false` im Entwicklungsbaum)

Später Geladenes gewinnt.

### 3.2 build.conf

| Schlüssel | Default | Bedeutung |
|---|---|---|
| `SBRANCH_MODE` | `date` | Versions-String: `fixed` / `date` (`JJMMTTHH` + 3 Zeichen Branch, z. B. `26030610sta`) / `datetime` |
| `SBRANCH_FIXED` | | String für `fixed`. Kommt der feste Name aus `build.local.conf`, muss ihn die Kommandozeile bestätigen: `CONFIRM_SBRANCH_FIXED=<Name>` |
| `RELEASE_CHECK_URL` | | Basis-URL der veröffentlichten Firmware (`<URL>/<zweig>/<verz>/sysupgrade/<zweig>.manifest`). Leer: Release-Name nur gegen fertige Läufe unter `images/` geprüft |
| `RELEASE_CHECK_BRANCHES` | `stable broken experimental` | Zweige, deren Manifeste die Release-Prüfung liest |
| `MAKECLEAN` | `false` | einmal je Lauf `make clean` für jedes Target |
| `GITRESET` | `false` | Gluon, Module und Feeds hart auf den Remote-Stand |
| `MAKE_J_VAL` | `0` | make-Jobs, 0 = Kerne × `MAKE_J_FACTOR` |
| `MAKE_J_FACTOR` | `2` | |
| `BROKEN` | `1` | auch als broken markierte Geräte bauen |
| `AUTOUPDATER_ENABLED` | `true` | Branch kommt aus Feld 1 der Sites-Datei |
| `VERBOSE_BUILD` | `true` | `V=s`, volles Log |
| `BUILD_LOG` | `false` | zusätzlich Gluons eigene Logs |
| `BUILD_LOG_TIMESTAMPS` | `true` | `[HH:MM:SS]` vor jeder Zeile (braucht gawk) |
| `GLUON_SITE_VERSION` | Datum | Versionsstempel der site.conf |
| `GLUONDEVICES` | leer | leer = alle Geräte, sonst Liste |
| `GLUON_COMMIT` | leer | leer = Kopf des Gluon-Zweigs aus der sites-Datei; gesetzt = genau dieser Commit (muss auf dem Zweig liegen, sonst Abbruch), wirkt nur mit `GITRESET=true` (der golden tree setzt es immer), geht in den Fingerabdruck und in `build-info.txt` ein |
| `SIGNKEY_FILE` | `untrustworthy-buildbot-signkey.priv` | Schlüssel unter `buildkeys/`, mit dem der Build das Manifest signiert. **Achtung:** Sein Inhalt steht im Baulog, das neben den Images liegt (`site/build.log.gz`). Bei Neanderfunk ist dieser Schlüssel absichtlich öffentlich. Wer einen geheimen einträgt, darf die Logs nicht veröffentlichen |
| `APK_PUBKEY_FILE` | leer | ab OpenWrt 25.12: öffentlicher Teil des Schlüssels für die apk-Paketfeeds, unter `buildkeys/` (3.5) |
| `APK_SIGNKEY_FILE` | leer | dazu der private Teil, absoluter Pfad auf dem Build-Host, gehört in `build.local.conf` (3.5) |
| `GLUON_REPO` | Gluon auf GitHub | Quelle für den ersten Klon von `gluon/`, etwa ein lokaler Spiegel; auch aus der Umgebung |
| `BUILD_ORDER` | `domain` | seriell: `domain` (alle Targets einer Domain) oder `target` (alle Domains eines Targets) |
| `BUILD_TIMES_FILE` | `build-times.csv` | CSV je Bauschritt, wird angehängt |
| `WORKERS` | `1` | Zahl gleichzeitiger Targets; `auto` = Empfehlung des letzten Laufs |
| `WORKER_START_DELAY` | `60` | Sekunden Versatz beim Hochfahren der Worker |
| `WORKERS_AUTO_START` | `3` | Startwert für `auto` ohne Empfehlung |
| `GOLDEN_COMPILE` | `true` | Parallelbetrieb: `true` = golden tree mit der ersten Domain seriell durchbauen; `false` = Baum je Target, golden tree nur vorbereiten, jeder Worker baut sein Target über alle Domains (7.3) |
| `METRICS` | `true` | Collector sampelt Last, Empfehlung für den nächsten Lauf |
| `SPACE_CHECK` | `true` | Platzschätzung vor dem Lauf: wird es knapp, weniger Worker, unter zwei Abbruch (7.7) |
| `SPACE_UNIT_MB` | `250` | je Domain × Target |
| `SPACE_TARGET_MB` | `50` | je Target einmal (opkg-Feeds) |
| `SPACE_WORKER_BASE_MB` | `3000` | je Worker, upperdir erste Domain |
| `SPACE_WORKER_DOMAIN_MB` | `200` | je Worker und weitere Domain |
| `SPACE_WORKER_FULL_MB` | `15000` | je Worker, upperdir mit ganzem Targetbau (statt `SPACE_WORKER_BASE_MB` bei `GOLDEN_COMPILE=false`; Schätzwert, noch nicht gemessen) |
| `SPACE_RESERVE_MB` | `20480` | wird nicht verplant |
| `DISK_FULL_MB` | `1024` | darunter nennt ein Abbruch die volle Platte als Ursache |
| `DOWNLOAD_ATTEMPTS` | `5` | Versuche bei Netzfehler (jeder Netzschritt), `0` = kein Vorab-Download |
| `DOWNLOAD_RETRY_DELAY` | `30` | Sekunden zwischen diesen Versuchen |
| `OVERLAY_WARN_KB` | `448` | Overlay-Prüfung nach jedem Bauschritt: Warnung, wenn das jffs2-Overlay eines NOR-Geräts darunter liegt (KB); `0` = aus |
| `NET_WAIT_INTERVAL` | `600` | Schlafmodus: alle so viele Sekunden prüfen, ob das Netz wieder da ist |
| `NET_WAIT_MAX` | `7200` | Schlafmodus: danach Aufgabe; `0` = kein Schlafmodus |
| `NET_CHECK_HOST` | `github.com` | Netzprüfung: Namensauflösung + TCP 443 |
| `DATE_SUFFIX_FORMAT` | `+%s` | Name des Ausgabeverzeichnisses |
| `SITE_COPY_EXCLUDES` | `*.old *.backup *~ *.nonworking` | nicht ins Site-Verzeichnis kopieren |

### 3.3 targets.conf

- `GLUON_TARGETS=( … )`, Reihenfolge = Baureihenfolge.
- Deaktivieren mit führendem `-` (bleibt sichtbar an seinem Platz).
- Kommentar hinter dem Target in derselben Zeile erlaubt.

### 3.4 domains.conf und Sites-Datei

- `SITES_FILE` – z. B. `sites.nefall.multi` (stable) oder `sites.nefall.multi.bro` (broken).
- `DOMAINS_INCLUDE=( all )` oder eine Liste von **Template-Namen** (Feld 3,
  z. B. `21_dias-key`); `DOMAINS_EXCLUDE` gewinnt.
- Unbekannter Name → Abbruch (kein stilles Falschbauen).
- Reihenfolge der Domains kommt aus `DOMAINS_INCLUDE`, nicht aus der Sites-Datei.
- Sites-Datei: eine Zeile je Variante, **33 Felder**, Tab/Leerzeichen getrennt,
  `#`-Zeilen und Leerzeilen werden übersprungen.
  - Feld 1 `RELBRANCH` (stable/broken → Autoupdater-Branch, Manifest)
  - Feld 2 `GLUONBRANCH`, Feld 3 `TEMPLATE_NAME`, Feld 4 `SITE_CODE`, …
    Alle Felder mit Platzhalter und Beispiel: [`sites-datei.md`](sites-datei.md)
  - Die Domainauswahl (`DOMAINS_INCLUDE`/`EXCLUDE`) greift über Feld 3. Wo
    mehrere Zeilen dieselbe Vorlage nutzen (Multidomain: ffnef-multi und
    ffnef-multi-key, beide `multidomain`), wählt sie beide zusammen.
- Templates: `templates/<name>` ist entweder ein eigenes Verzeichnis (bei uns
  `templates/multidomain/` mit `site.conf`, `site.mk`, `domains/`, `i18n/`,
  von einem Generator erzeugt) oder eine Symlink-Kette, die in
  `templates/common/` endet. Platzhalter wie `SITECODE`, `KEYFILESSH` ersetzt
  build.sh.

### 3.5 Schlüssel für die apk-Paketfeeds (ab OpenWrt 25.12)

OpenWrt 25.12 signiert die Paketindizes (`packages.adb`) mit
`openwrt/private-key.pem` und legt `openwrt/public-key.pem` als
`/etc/apk/keys/public-key.pem` in jedes Image. Fehlt das Paar, erzeugt der Bau
still ein eigenes, das nirgends gesichert ist.

Betroffen sind nur die Paketfeeds (`apk add` auf dem Knoten), nicht Autoupdater
und Manifest-Signaturen. Kommen Images und Feed aus Builds mit verschiedenen
Paaren, lehnt `apk` den Feed ab (`UNTRUSTED signature`). Die bisherigen
`key-build*` haben ein anderes Format und ersetzen das Paar nicht.

**Ohne `build.sh`** genügt es, beide Dateien nach `make update` und vor dem Build
als `private-key.pem` und `public-key.pem` nach `openwrt/` zu kopieren.

**Mit `build.sh`:**

- **Öffentlicher Teil** im Konfigurationsrepo unter `buildkeys/`,
  `APK_PUBKEY_FILE` in `build.conf` nennt den Dateinamen.
- **Privater Teil** nur auf dem Build-Host, außerhalb jedes Checkouts, Rechte
  600, `APK_SIGNKEY_FILE` in `build.local.conf` nennt den absoluten Pfad. Das
  Original gehört verschlüsselt in einen Vault (etwa Ansible Vault). Wer ihn
  hat, kann Pakete signieren, die Knoten installieren.

Paar erzeugen (EC prime256v1, wie OpenWrt selbst):

```
( umask 077; openssl ecparam -name prime256v1 -genkey -noout -out privat.pem )
openssl pkey -in privat.pem -pubout -out oeffentlich.pem
```

- Vor dem Lauf prüft build.sh, ob beide Teile da sind, zusammengehören und der
  private nur für den Benutzer lesbar ist. Sonst bricht es ab.
- Nach `make update` und vor dem Start der Worker liegt das Paar im
  OpenWrt-Baum, alle Worker signieren also mit demselben.
- Der öffentliche Teil geht in beide Fingerabdrücke ein: Ein Wechsel baut den
  golden tree neu, `build-info.txt` und `herkunft.txt` nennen seinen Hash.
- Ohne `APK_PUBKEY_FILE` baut es wie bisher, mit Warnung und einem Paar je
  Baum. Ein OpenWrt mit opkg ignoriert beide Werte.
- Test: `tests/apk-schluessel.sh`

### Erzeugte Vorlagen

Wer eine Vorlage per Skript aus anderen Dateien erzeugt, kann eine
Prüfsummendatei `templates/<name>.sha256` daneben legen (Format von
`sha256sum`, Pfade ab dem Konfigurationsverzeichnis) und darin Eingaben und
Ergebnis nennen. Passt eine Datei nicht mehr, bricht build.sh in der
Vorabprüfung ab und nennt sie. Ohne die Datei ändert sich nichts. Anlass: Am
25.12.2026 stand eine Korrektur nur in der Eingabe, und ein voller Lauf baute
ohne sie. Test: `tests/erzeugte-vorlagen.sh`

---

## 4. Ablauf eines Laufs

### 4.1 Start

1. Optionen trennen, cwd prüfen, Benutzer prüfen, die drei Konfigurationen
   laden. Der Bau läuft nur als der Benutzer, dem der Checkout der
   Konfiguration gehört, und nie als root. Sonst bricht er ab, bevor er etwas
   schreibt, auch mit `--detach` (Test: `tests/benutzer.sh`)
2. `resolve_workers` (`auto` → Zahl), bei `WORKERS` ≥ 2 → `BUILD_ORDER=parallel`
3. `preflight_check` – **alle** Mängel auf einmal, in zwei Sorten:
   - **für den Bau nötig → Abbruch:** git make patch sed grep awk find xargs
     cp rsync sort tee date stat mktemp gzip sha256sum getconf sync df tail
     getent timeout paste, `/usr/bin/ecdsasign` (Paket ecdsautils),
     Signaturschlüssel lesbar, erzeugte Vorlagen aktuell
   - **Parallelbetrieb** (unshare, setsid, flock, bash ≥ 5.1, **Selbsttest**
     mit echtem rootless Overlay-Mount, siehe 7.9) fehlt bei `WORKERS` ≥ 2 →
     Abbruch; seriell mit einem Worker und der konfigurierten `BUILD_ORDER`
     nur mit `--force`
   - **nur für Zugaben → fette Warnung, Lauf geht weiter:**
     - python3 → ohne Collector (`METRICS=false`) und ohne Overlay-Prüfung
       nach dem Bau
   - Jeder solche Rückfall steht am Ende des Laufs noch einmal im Log
     („Dieser Lauf lief NICHT wie konfiguriert“), wie auch der Rückfall der
     Platzprüfung
   - danach `ensure_gluon_tree`: fehlt `gluon/`, wird es geklont – voll (Tags
     für die Gluon-Version), Branch aus Spalte 2 der Sites-Datei, Quelle
     `GLUON_REPO` (Vorgabe GitHub). Ein vorhandener Baum bleibt, wie er ist;
     auf Stand bringt ihn `GITRESET`
4. `tests/check-site-conf.sh --optional` – Lua-Syntax von site.conf,
   domains/*.conf und image-customization.lua samt ihren include()-Teilen
   (ohne Lua nur Warnung). Gluons semantische Prüfung ohne Bau: von Hand
   `tests/check-site-gluon2025.sh <gluon> <assemblierte-site> [feeds ...]`,
   Aufruf im Kopf des Skripts
5. SBRANCH bestimmen, Sites-Datei parsen, `release_name_check` (der
   Release-Name darf noch nicht vergeben sein, siehe 3.2
   `RELEASE_CHECK_URL`), Targets auflösen
6. `prepare_run_state` – neuer Lauf / `--resume` / `--restart`
7. `space_check` – reicht der Platz? Sonst weniger Worker, unter zwei Abbruch
   (seriell nur mit `--force`, 7.7)
8. `generate_all_site_configs` – je Domain `assembled/<template>/<code>/`
   aus dem Template, Platzhalter ersetzt (**räumt `assembled/` jedes Mal**)
9. `write_run_origin soll` – `images/running/buildinfo/herkunft.txt` mit den
   Soll-Ständen, vor prepare; nach prepare kommt die volle Fassung
10. `build_all_images`

### 4.2 prepare (einmal je Lauf, bzw. einmal je golden tree)

- `GITRESET`: Gluon `reset --hard origin/<branch>`, Module `reset --hard` +
  `clean -fd` (ohne `-x`: dl/, build_dir/, staging_dir/ bleiben)
- `prepare.sh pre-update` – holt die Patch-Repos aus `patchrepos` am
  gepinnten Commit nach `patch-repos/<name>` (braucht Netz, drei Versuche),
  dann Patches, die `make update` anwenden soll: erst `apply.sh pre-update`
  der Patch-Repos, dann `patches/`
  - Liegt im Arbeitsverzeichnis eine `patchrepos.local` (gitignored, wie
    `build.local.conf`), liest prepare.sh sie zusätzlich. Sie hat die Form
    der Pin-Datei und ergänzt `PATCHREPOS` (`PATCHREPOS="$PATCHREPOS <name>"`
    plus `PATCHREPO_<NAME>_REPO/_BRANCH/_COMMIT`). Gedacht für Patch-Repos,
    die nicht öffentlich sind. Herkunft und Fingerabdruck des golden tree
    berücksichtigen sie.
- `make update` – OpenWrt und Feeds holen und patchen
- nur auf einem frischen Baum: Host-Werkzeuge von OpenWrt vorab mit `make -j`
  bauen (`build_host_tools`). Gluons `make config` braucht sie und baute sie
  sonst im nächsten Schritt auf einem Kern (gemessen: 29 min statt 7). Scheitert der
  Schritt, folgt eine Warnung, und es geht auf einem Kern weiter
- `MAKECLEAN`: `make clean GLUON_TARGET=…` für jedes Target
  (löscht `build_dir/target-*`, `staging_dir/target-*`, `bin/`; Toolchain bleibt)
- `prepare.sh post-update` – Patches auf openwrt/ und Gluon-Pakete: prüft,
  dass die Patch-Repos sauber auf ihrem Pin stehen, ruft deren
  `apply.sh post-update` und danach `patches/<gruppe>/*.sh` (alle über
  `lib-patch.sh`, idempotent über Marker)
- danach `make list-targets`: kennt Gluon ein Target des Laufs nicht (etwa
  ein Tippfehler in `targets.conf`), Abbruch vor dem golden tree
- Quellen herunterladen (`make download` je Target, nacheinander); bei
  `GOLDEN_COMPILE=false` stattdessen je Worker (7.3)
- Log: `assembled/prepare.log`, später in jedes Site-Verzeichnis kopiert

### 4.3 Bauschritt (Domain × Target)

- `make GLUON_TARGET=<t> V=s -j <n> --output-sync=recurse` mit
  - `GLUON_SITEDIR=assembled/<template>/<code>`
  - `GLUON_IMAGEDIR=images/running/<template>/<code>`
  - `GLUON_PACKAGEDIR=images/running/packages`
  - `GLUON_AUTOUPDATER_BRANCH=<RELBRANCH>`, `BROKEN`, `GLUON_SITE_VERSION`, ggf. `GLUON_DEVICES`
- Paketfeeds (opkg, ab OpenWrt 25.12 apk) nach
  `images/running/opkg-<gluon>/gluon-<sbranch>/<target>/`
- Log während des Schritts: `assembled/<template>/<code>/build-<target>.log`
- nach Erfolg: Log **sofort gepackt** nach `…/site/build-<target>.log.gz`,
  dann Zustand `build` vermerkt, Bauzeit notiert
- Seriell nach `BUILD_ORDER`: `domain` = Targets innen, `target` = Domains innen

### 4.4 Abschluss (finalize, je Domain)

- `make manifest` → `sysupgrade/<RELBRANCH>.manifest`
- `esign` signiert das Manifest (`/usr/bin/ecdsasign`). Scheitert das, bricht
  der Lauf ab, das Manifest bleibt unverändert (Test: `tests/esign.sh`)
- Site-Konfiguration, build.sh, die drei Konfigurationen, prepare.log ins
  Site-Verzeichnis
- `build-info.txt` (Herkunft, siehe 6)
- `geraete-<version>.md` (Geräteliste für die Release Notes, siehe 6)
- `build.log.gz` aus den Target-Logs (Targetreihenfolge) + Finalize-Log,
  Einzelteile erst nach dem Zustand `finalize` weg
- Seriell mit `BUILD_ORDER=domain`: direkt nach der Domain; sonst am Ende

### 4.5 Ende des Laufs

- Collector stoppen, Empfehlung übernehmen (nur bei Erfolg)
- `compress_build_logs` – Rückfallebene für ungepackte Alt-Logs
- Zustandsdatei und Statusverzeichnis löschen
- `images/running` → `images/images-<epoch>`
- Kasten mit den Eckdaten als Letztes im Log:

  ```
  ==============================================================================
   Lauf     26091021bro -> images/images-1789067658  (parallel, 6 Worker)
   Dauer    2 h 04 min  (prepare 21 min, je Domain im Mittel 20 min)
   Umfang   5 Domains x 6 Targets = 30 Bauschritte
   Worker   4.6 Erl von 6  (Parallelphase 41 min, 24 Bauschritte)
   Images   … (sysupgrade …, factory …, other …)
   Groesse  …: Images …, Pakete …, opkg …, Logs …
   Platte   … GB frei unter <Checkout>
  ==============================================================================
  ```

- darunter, falls der Lauf nicht wie konfiguriert lief (seriell statt
  parallel, weniger Worker, ohne Metriken), noch einmal die fette Warnung

---

## 5. Zustand, Abbruch, Resume

- Zustandsdatei `images/running/.build-state`:
  - Kopf: `sbranch`, `date_suffix`, `site_version`, `domains`, `targets`,
    `steps` (Anzahl), `fingerprint`, `started`, dann `workers` (wirksame
    Worker nach der Platzprüfung, bei `--resume` erneut nach `resumed`).
    Dieselbe Angabe steht als Zeile „Umfang: …“ am Anfang des Logs
  - danach je erledigtem Schritt eine Zeile `build <template> <code> <target>`
    bzw. `finalize <template> <code> -` (O_APPEND, mehrere Worker gleichzeitig ok)
- Fingerabdruck des Laufs über: BUILD_ORDER, Targets, Domains, alle
  Konfigurationen inkl. `build.local.conf`, Sites-Datei, `templates/`,
  `patches/` und, falls vorhanden, `patchrepos.local` (sha256; diese erst seit
  22.12.2026, vorher blieb ein neuer Pin darin beim Fortsetzen unbemerkt). Weicht er bei `--resume` ab → Abbruch, denn eine
  Fortsetzung mit anderen Eingaben ist keine. Typischer Fall: `git pull`
  zwischen Abbruch und `--resume`. Die Meldung nennt `--restart` als Ausweg,
  und darüber steht, was sich geändert hat: `targets: a b -> a b c`,
  `geaendert: templates/common/modules`, `neu:`/`entfernt:`. Die Grundlage
  dafür ist `images/running/.build-fingerprint`: dieselben Eingaben, je Posten
  eine Zeile. Konfigurationsdateien stehen dort nur mit Hash, weil `running/`
  über den Webserver lesbar sein kann.
- Bei `--resume` zeigt die Zeile „Firmware-Version (SBRANCH)“ keinen frisch
  berechneten Wert. Es gilt der aus der Zustandsdatei, `Release:` darunter.
  Automatisch fällt `--resume` bewusst **nicht** darauf zurück, weil das
  womöglich Stunden fertiger Images wegwerfen würde.
- `--resume` übernimmt SBRANCH, Ausgabeverzeichnis und Site-Version aus der
  Zustandsdatei – ein Lauf, **ein** Release-String.
- Was einen Abbruch überlebt:

| Was | überlebt? |
|---|---|
| Images fertiger Schritte | ja (`images/running`) |
| Logs fertiger Target-Schritte | ja, gepackt im Site-Verzeichnis |
| `build.log.gz` fertiger Domains | ja |
| Log des abgebrochenen / gescheiterten Schritts | nein (`assembled/` wird geräumt) |
| Bauzeiten je Domain | ja (`images/running/.site-seconds`) |

- Abbruch per Strg-C / TERM: EXIT-Trap schreibt `run_end` in die Zeiten-CSV,
  beendet Collector und Worker (TERM, nach 10 s KILL, ganze Prozessgruppen).
- Bei `df` unter `DISK_FULL_MB` nennt der Abbruch die volle Platte ausdrücklich.

### 5.1 Netzausfall: Wiederholung und Schlafmodus

Anlass: In der Nacht zum 12.09.2026 fiel am Standort unseres Bauhosts das Netz
aus. Der Lauf endete um 00:04 im golden tree, weil `make` beim Bauen von
ath79-mikrotik eine Quelle nachholen wollte. Seitdem laufen alle Schritte, die
am Netz hängen, über `net_retry`: `git clone` (Gluon), `make update`,
`make download` und jeder Bauschritt, im Hauptprozess wie in den Workern.

Nach einem Fehler:

1. **Kein Netzproblem**, also kein Netzfehler in der Ausgabe dieses Versuchs
   und `NET_CHECK_HOST` erreichbar: Abbruch sofort, wie vorher. Ein
   Compilerfehler oder ein Patch-Konflikt wird durch Warten nicht besser.
2. **Netzfehler** (curl, wget, git, `download.pl`, Resolver) oder Netz weg:
   bis zu `DOWNLOAD_ATTEMPTS` Versuche im Abstand von `DOWNLOAD_RETRY_DELAY`,
   für den kurzen Aussetzer.
3. **Netz wirklich weg** nach diesen Versuchen: **Schlafmodus**. Alle
   `NET_WAIT_INTERVAL` (10 min) wacht er auf und prüft das Netz. Ist es wieder
   da, folgt derselbe Schritt noch einmal, mit frischen Versuchen. `make` baut
   dabei nur, was fehlt, der Schritt macht also dort weiter, wo er stand.
   Nach `NET_WAIT_MAX` (2 h) ab dem ersten Einschlafen gibt er auf, dann greift
   der Abbruch wie in 5 (`--resume`). Gedacht ist das für Bauarbeiten am
   Verteiler, einen abgeschalteten Switch oder eine Routingstörung, die meist
   nach einer Stunde vorbei sind.
4. **Netz da, der Netzfehler bleibt trotzdem** (Quelle weg, Hash passt nicht):
   Aufgabe nach den Versuchen aus 2, ohne Schlafmodus.

Die Netzprüfung löst `NET_CHECK_HOST` auf und baut eine TCP-Verbindung auf
Port 443 auf. Die Namensauflösung allein genügt nicht, weil der DNS-Cache des
Routers bei einem Leitungsausfall oft noch antwortet.

Im Log sieht das so aus, mit Uhrzeit, beim Bauschritt auch im Log des
Schritts:

```
[03:12:40] Bauschritt 01_vel/ath79-mikrotik: Netzfehler (Could not resolve host), Versuch 1 von 5 - naechster in 30 s.
...
[03:14:52] Bauschritt 01_vel/ath79-mikrotik: kein Netz (Could not resolve host). Schlafmodus: Pruefung alle 10 min, Aufgabe um 05:14.
[03:24:52] Bauschritt 01_vel/ath79-mikrotik: Schlafmodus, noch kein Netz.
[03:34:53] Bauschritt 01_vel/ath79-mikrotik: Netz wieder da nach 20 min Schlafmodus - neuer Versuch.
```

- Während des Schlafs steht der Prozess in der Phase `netwait` (7.5). Der
  Collector zählt ihn dann nicht als belegt, sonst verzerrte ein langer Schlaf
  die Empfehlung.
- Die Wartezeit zählt nicht zur Bauzeit in `build-times.csv`, damit die
  LPT-Reihenfolge (7.2) des nächsten Laufs stimmt. Der Schritt meldet sie
  gesondert.
- Im Parallelbetrieb schläft jeder Worker für sich. Fällt das Netz aus,
  während sechs Worker Quellen nachholen, schlafen alle sechs und wachen
  unabhängig voneinander auf.
- `NET_WAIT_MAX=0` schaltet den Schlafmodus ab, die Wiederholungen aus 2
  bleiben.

---

## 6. Ausgabe und Logs

```
images/
  running/                          während des Laufs
    .build-state                    Zustand (5)
    .build-fingerprint              Eingaben je Posten, für die Meldung bei --resume (5)
    .site-seconds                   Bauzeit je Domain
    .status/<main|target>           Phase je Prozess (7.5)
    buildinfo/                      Collector live: <lauf>.metrics.csv, .io.csv, .io-top.csv, .collector.log
                                    herkunft.txt: Pins und Commits, gleich nach dem Start
    packages/                       Gluon-Pakete
    opkg-<gluon>/gluon-<sbranch>/<target>/<sub>/    Paketfeeds, etwa opkg-2025.1.x (auch bei apk)
    <template>/<code>/
      sysupgrade/  factory/  other/ Images, Manifest
      site/                         Site-Konfig, build.sh, Konfigs,
                                    prepare.log, build-info.txt, build.log.gz
  images-<epoch>/                   fertiger Lauf
    buildinfo/                      <lauf>.summary.txt, .empfehlung.txt, .metrics.csv.gz,
                                    .io.csv.gz, .io-top.csv.gz, .build-times.csv, .collector.log,
                                    herkunft.txt, config-*, config-diff-*, rootfs-*, overlay-*.txt
assembled/                          erzeugte Site-Konfigs, Roh-Logs laufender Schritte
.overlays/                          Parallelbetrieb: Worker-Overlays, golden.fingerprint,
                                    golden.prepare.log
metrics/                            Collector: <lauf>.csv, .io.csv, .io-top.csv, .log,
                                    <lauf>.empfehlung.txt
build-times.csv                     Zeiten aller Läufe
```

| Datei | Inhalt |
|---|---|
| `site/build.log.gz` | komplettes Log der Domain, ein gzip-Member, `zless`/`zgrep` |
| `site/build-<t>.log.gz` | nur während des Laufs: fertige Targets vor dem Abschluss |
| `site/prepare.log` | Patch- und Update-Protokoll |
| `site/build-info.txt` | Release, Domain, Bauzeit der Domain, Lauf von–bis, Host, Aufruf, Commits von Firmware-Repo, Gluon, Modulen und Patch-Repos (Soll vs. Ist), Kernel- und WLAN-Treiberversionen der gebauten Targets |
| `site/geraete-<version>.md` | Geräteliste für Menschen: Modell, Hinweis (baugleich, kein Auto-Update, eingeschränkt), Target, nach Hersteller. Zum Kopieren nach `docs/` im Firmware-Repo und Verlinken in den Release Notes. Der Text darüber kommt aus `docs/geraeteliste-kopf.md` im Firmware-Repo (`{VERSION}` wird ersetzt, ohne die Datei fehlt nur der Text). Fehlen die Angaben zu einem Target, gibt es keine Liste und eine Zeile im Log. `scripts/geraeteliste.py`, Test: `tests/geraeteliste.sh` |
| `build-times.csv` | `run_id,timestamp,epoch,build_order,phase,template,site_code,target,seconds,note`; Phasen `run_start`, `prepare`, `download` (je Worker, 7.3), `build`, `finalize`, `run_end` |
| `.overlays/<target>.log` | Ausgabe eines Workers |
| `detached.log` | Konsolenausgabe, nur bei `--detach` ohne tmux und screen |
| `buildinfo/herkunft.txt` | schon während des Laufs: Release, Aufruf, Commits von Firmware-Repo und Buildsystem, Gluon-Pin, Feed-Pins der Site und Patch-Repos. Zuerst gleich nach dem Zusammenbau der Sites (nur Soll), nach prepare noch einmal mit Soll gegen Ist wie in `build-info.txt`. Module und Patch-Repos gelten für die erste Domain. Hinter jedem Repo steht `sauber` oder `N Aenderungen`: die Zahl der Zeilen von `git status --porcelain`, also geänderte **und unversionierte** Dateien (von Git ignorierte wie `*.local.conf` zählen nicht). |
| `buildinfo/<lauf>.summary.txt` | der Kasten vom Laufende (Dauer, Umfang, Erlang, Images, Größen) |
| `buildinfo/<lauf>.empfehlung.txt` | Empfehlung und Kennzahlen des Collectors (7.6) |
| `buildinfo/<lauf>.metrics.csv(.gz)` | 1-s-Proben: CPU, iowait, Platte, steal, Phasen, Dirty/Writeback; während des Laufs live als `.csv` |
| `buildinfo/<lauf>.io.csv(.gz)` | Lese-/Schreiblast je Worker und Sekunde (7.6) |
| `buildinfo/<lauf>.io-top.csv(.gz)` | stärkste Prozessnamen je Worker, alle 10 s (7.6) |
| `buildinfo/<lauf>.build-times.csv` | die Schrittzeiten nur dieses Laufs |
| `buildinfo/<lauf>.collector.log` | Ergebniszeile des Collectors |
| `buildinfo/config-<template>-<site>-<target>.txt` | OpenWrt-`.config` der ersten Site je Target; für jede weitere Site `config-diff-…` mit `diff -u` dagegen (Diagnose, 7.9d) |
| `buildinfo/kernel-<template>-<site>-<target>.txt` | Kernel- und WLAN-Treiberversionen aus dem OpenWrt-Manifest, gleich nach dem Bau abgelegt; daraus entsteht der Abschnitt in `build-info.txt` |
| `buildinfo/rootfs-<template>-<site>-<target>.txt` | Größe von `root.orig-*`, Zahl und Summe der Geräte-Rootfs, die 25 größten Dateien (Diagnose, 7.9c) |
| `buildinfo/overlay-<template>-<site>-<target>.txt` | freier Overlay-Platz je Gerät nach dem Bau, Warnung bei knappen Geräten (braucht python3) |
| `buildinfo/geraete-<template>-<site>-<target>.json` | gebaute Geräte des Targets mit lesbaren Namen, gleich nach dem Bau erfasst; daraus entsteht `site/geraete-<version>.md` |

- Kontrolle eines Laufs: Zahl der `build`-Zeilen je `run_id` gegen `steps`
  aus `run_start`; ohne `run_end` wurde hart abgeschossen.
- `buildinfo/` liegt beim Lauf selbst: Wer die Images sieht, etwa über den
  Webserver, sieht auch, wie der Lauf lief, und muss nicht auf dem
  Buildhost suchen. Während des Laufs sind CSV und Log Hardlinks auf die
  Dateien in `metrics/`. Das Verzeichnis wird also live mitgeschrieben, und
  `metrics/` behält die Historie auch nach dem Wegräumen alter `images-*`.
  Bei `--resume` stehen dort mehrere Lauf-IDs, jede mit ihrem Teil.

---

## 7. Parallelbetrieb

### 7.1 Idee

- Ein Imagebau lastet die Maschine schlecht aus (8 % in Folgedomains, siehe 8.3),
  `make -j` wirkt nur **innerhalb** eines Targets.
- Also mehrere Targets gleichzeitig, jedes in einem **eigenen Overlay** über
  einem gemeinsamen, durchgebauten Baum.
- Parallel über die **Target-Achse**, nicht über Domains:
  - Targets teilen keinen Schreibpfad (bin/, staging_dir, tmp)
  - Overlay-Delta gehört dem Target: 2,8 GB + 0,2 GB je weitere Domain, statt 2,8 GB je Domain × Target
  - `.config` wird 22-mal statt tausendfach umgeschrieben
- Einschalten: `WORKERS=6` (oder `auto`) in `build.local.conf`.
  Ausschalten: `WORKERS=1` – seriell wie früher, ohne Overlay.

### 7.2 Ablauf

1. **golden tree** sicherstellen (7.3)
2. Warteschlange aller Targets, **die längsten zuerst** (Mittel der
   Bauschritte je Target im jüngsten früheren Lauf laut `build-times.csv`,
   Targets ohne Vorgeschichte vorn); bis zu `WORKERS` gleichzeitig, Start im
   Abstand von `WORKER_START_DELAY`. Die Reihenfolge steht im Log
3. `make -j` je Worker: Kerne × `MAKE_J_FACTOR` **geteilt durch die Zahl
   gleichzeitig möglicher Worker**, mindestens 2 (unser Bauhost, 6 Worker:
   `-j 12` statt 72). Der golden tree im Hauptprozess baut mit dem vollen
   Wert. Ein ausdrückliches `MAKE_J_VAL` gilt unverändert
4. Jeder Worker: **ein Target über alle Domains**, in seinem Overlay
5. Worker fertig → Overlay verwerfen, nächstes Target starten
6. Alle fertig → Abschluss aller Domains seriell im Hauptprozess (4.4)

- `BUILD_ORDER` aus der Konfiguration gilt hier nicht (intern `parallel`);
  sie greift wieder beim Rückfall auf seriell.

### 7.3 golden tree

- Der normale `gluon/`-Baum, einmal vollständig durchgebaut:
  prepare mit **erzwungenem** `GITRESET` + `MAKECLEAN`, dann Domain 1 seriell
  über alle Targets direkt im Baum.
- Danach nur noch gelesen (lowerdir aller Overlays).
- Fingerabdruck in `.overlays/golden.fingerprint`, gebildet aus den
  **Eingaben** (nicht über den Baum):
  - Gluon-Commit: `GLUON_COMMIT`, wenn gepinnt, sonst `origin/<branch>`
  - Targets (sortiert), `GLUONDEVICES`, `BROKEN`
  - gcc- und libc-Version
  - `patches/` und alle Dateien unter `templates/` (sha256, ohne
    Editor-Reste, ohne Symlinks); die Pin-Datei `templates/common/patchrepos`
    gehört dazu, ein neuer Pin eines Patch-Repos baut den golden tree also
    neu. Ebenso eine `patchrepos.local`, falls vorhanden. Bis 20.12.2026 zählte nur `templates/common/`, eine Änderung an
    `templates/multidomain/site.mk` oder deren `image-customization.lua` baute
    den golden tree nicht neu.
- Passt der Fingerabdruck → prepare entfällt komplett, der Baum bleibt unberührt.
  `prepare.log` kommt dann aus `.overlays/golden.prepare.log`, der Kopie vom
  Aufbau des golden tree. Bis 22.12.2026 fehlte es in solchen Läufen, und mit
  ihm der Abschnitt "Patches" in `build-info.txt` (zuerst bemerkt an
  26122201sta, das auf dem golden tree von 26122112bro baute).
- Passt er nicht → Neuaufbau. Datei wird vorher gelöscht, ein abgebrochener
  Aufbau gilt also nie als gültig.
- Serieller Lauf mit `MAKECLEAN` oder `GITRESET` verwirft den Fingerabdruck
  ebenfalls (der Baum ist danach ein anderer).
- Der Aufbau läuft mit voller Parallelität. Ist die Toolchain eines Targets
  noch nicht gebaut, kann er an einer Race Condition von OpenWrt scheitern
  (27.09.2026, x86-64: Paket `perl` fand das Host-perl in `staging_dir/hostpkg`
  halb geschrieben vor). Abhilfe `--resume`; scheitert es erneut an derselben
  Stelle, untersuchen. Bewusster Tradeoff gegen einen seriellen ersten Bau,
  siehe README.

#### Baum je Target (`GOLDEN_COMPILE=false`)

- Für Läufe mit wenigen Domains (Multidomain: key und nokey). Dort war golden
  der größte Posten: `26111803bro` (2 Domains × 6 Targets, 5 Worker) 3 h 01 min,
  davon prepare 16 min, golden 120 min seriell, Parallelphase 42 min.
- prepare wie beim Neuaufbau (erzwungen `GITRESET` + `MAKECLEAN`), aber
  **ohne Download** und **ohne serielle golden-Phase**. Die Worker starten sofort und bauen
  jedes Target über **alle** Domains, die erste eingeschlossen.
- Toolchains und Host-Werkzeuge bleiben im Baum: Gluons `make clean` räumt
  nur `build_dir/target-*`, `staging_dir/target-*` und `bin/`. Fehlt eine
  Toolchain (neue Architektur), baut sie der Worker in seinem Overlay, bei
  jedem Lauf neu, bis wieder ein golden-Lauf sie in den Baum legt.
- Fingerabdruck mit Modus: `<fp>` = durchgebaut, `<fp> prepared` = nur
  vorbereitet. Ein durchgebauter Baum taugt auch hier (die Worker bauen
  darauf inkrementell), ein nur vorbereiteter nicht für `GOLDEN_COMPILE=true`:
  dort wird golden neu gebaut.
- **Download je Worker** (`worker_download`): Jeder Worker holt zu Beginn die
  Quellen seines Targets (`make download` mit der ersten Domain), bevor die
  erste Domain baut. Im prepare liefen die Targets nacheinander auf einem
  Kern: `26111822bro` 24 × 1:40 min = 40 min, fast ohne Netz, die Zeit geht
  in config und den Paketscan. Im Worker läuft der Schritt neben den
  Bauschritten der anderen her.
  - unter einer Sperre (`.overlays/download.lock`, flock), immer nur ein
    Worker zugleich: `openwrt/dl` ist für alle Worker dasselbe Verzeichnis
    (siehe 7.4), zwei Downloads derselben Datei schrieben sonst in dieselbe
    `.dl`-Datei. Beim Hochfahren wartet der vierte Worker so gut 5 min
  - seit 23.11.2026 läuft Gluons `make config` vorher außerhalb der Sperre
    (Site-Prüfung, Paketscan, defconfig; fasst `openwrt/dl` nicht an), unter
    ihr wiederholt `make download` den config-Schritt mit fertigem Scan in
    rund 30 s. Anlass: `26112222bro`, zusammen 18 min Wartezeit. Notiz in
    `build-times.csv`: `lock_wait=<s> config=<s>`
  - Ausgabe vorn im Log der ersten Domain (`build-<target>.log`), Zeit als
    Phase `download` in `build-times.csv`, die Wartezeit auf die Sperre als
    Notiz `lock_wait=<s>`; der Kasten zeigt beides in der Zeile „Download“
  - im Collector als Phase `download`: zählt für den Worker-Verkehr (Erlang)
    als belegt, nicht aber für „alle belegt“ (7.6)
  - bei `--resume` entfällt er für Targets, deren Domains alle gebaut sind
- Kosten: jeder Worker kompiliert alle Pakete seines Targets selbst, sein
  upperdir hält den ganzen Targetbau (`SPACE_WORKER_FULL_MB`). Bei vielen
  Domains bleibt `true` günstiger, weil golden dort nur ein kleiner Teil ist.
- Einschalten in `build.local.conf`; die Ausgabe nennt den Modus
  („parallel, Baum je Target“).

### 7.4 Isolation eines Workers (rootless)

```
build.sh (Hauptprozess, eigene UID)
 └─ setsid unshare -Urm scripts/ovl-enter.sh …        eigene Prozessgruppe,
     │                                                 User+Mount-Namespace, UID 0 darin
     ├─ mount --bind gluon  .overlays/<t>/lower         golden tree als lowerdir greifbar
     ├─ mount -t overlay … userxattr  auf gluon/        am ORIGINALPFAD
     ├─ mount --bind lower/openwrt/dl  gluon/openwrt/dl  dl/ am Overlay vorbei (OVL_SHARE)
     └─ unshare -U --map-user=<uid> build.sh --worker=<t>   wieder eigene UID
```

- **dl/ am Overlay vorbei** (`OVL_SHARE=openwrt/dl`, seit 19.11.2026): Was
  ein Worker herunterlädt, landet direkt im `openwrt/dl` des golden tree und
  überlebt das Verwerfen seines upperdir, für die anderen Worker und den
  nächsten Lauf. Vorher blieb es im upperdir und war mit ihm weg. Streng
  genommen ändert das die untere Schicht laufender Overlays; den Teilbaum
  liest aber kein Overlay, weil der Bind-Mount ihn in jedem Worker verdeckt.
  Fehlt `openwrt/dl` im golden tree oder ist es ein Symlink, bleibt es beim
  Overlay (Meldung im Worker-Log). `build_parallel` legt es vor dem Start der
  Worker an.

- **Eigenes Temp-Verzeichnis** (`TMP` und `TMPDIR` = `.overlays/<t>/tmp`,
  seit 25.11.2026): `/tmp` teilen sich alle Worker. luarocks 2.2.2 legt dort
  `luarocks_<name>-<Zufallszahl>` an und würfelt mit `os.time()` als Startwert;
  zwei Worker in derselben Sekunde bekamen dasselbe Verzeichnis, und luaposix
  scheiterte auf ath79-generic und x86-64 mit „Failed producing checksum“.
  luarocks liest `TMP`, OpenWrt setzt `TMPDIR` selbst auf `openwrt/tmp`. Das
  Verzeichnis geht mit dem Overlay-Verzeichnis weg.

- **Originalpfad**: OpenWrt schreibt absolute Pfade in `.prepared<hash>`;
  unter anderem Pfad würde alles neu gebaut.
- **eigene UID**: OpenWrt verweigert Builds als root.
- **chown unter fakeroot** (`FAKEROOTDONTTRYCHOWN=1`, seit 25.12.2026): Im
  Namespace gibt es nur die eigene UID, ein chown auf eine andere scheitert mit
  `EINVAL` statt `EPERM`. fakeroot übergeht nur `EPERM`. Ab OpenWrt 25.12 brach
  deshalb `package/install` auf jedem Target ab („failed to preserve …: owner“,
  Error 99), denn apk setzt den Eigentümer jeder Datei. Mit der Variablen lässt
  fakeroot das echte chown weg und merkt sich den Eigentümer nur, das Ergebnis
  ist dasselbe wie im seriellen Lauf. Test: `tests/ovl-enter.sh`.
- **userxattr**: Whiteouts ohne root in `user.*`-Attributen (Kernel ≥ 5.11).
- **Kernel-overlayfs, nicht fuse-overlayfs**: OpenWrt macht `rm -rf` und direkt
  danach `cp` an denselben Ort, fuse-overlayfs scheitert dort mit „File exists“.
- Mount lebt nur im Namespace – kein umount, Hauptprozess und andere Worker
  sehen den golden tree unverändert.
- Worker liest seinen Kontext (SBRANCH, Ausgabeverzeichnis, Site-Version) aus
  der Zustandsdatei, `BUILD_RUN_ID` aus der Umgebung.
- Kein root, kein sudo, kein Docker.

### 7.5 Phasen-Signale

- `images/running/.status/<main|target>`: `phase`, `target`, `domain`, `seit`, `pid`
- atomar geschrieben (tmp + mv)
- Phasen: `prepare`, `golden`, `build`, `finalize`, `download` (Worker bei
  `GOLDEN_COMPILE=false`, 7.3), dazu `netwait` im Schlafmodus (siehe 5.1). Die zählt der Collector nicht als belegt.
- Nutzen: Collector ordnet jede Lastprobe einer Phase zu; zum Mitlesen:
  `grep -H phase images/running/.status/*`

### 7.6 Collector und WORKERS=auto

- `scripts/buildcollect.py` läuft neben dem Lauf, 1 Probe/s:
  aktive Kerne, iowait, Plattenauslastung, Phase, **steal time**,
  **laufende und blockierte Prozesse**, **PSI** (cpu, io, memory)
- running/blocked (`/proc/stat`) und PSI (`/proc/pressure/*`, Anteil der Zeit
  mit Warten zwischen zwei Proben) zeigen, was die mittlere CPU verdeckt:
  - hoher `psi_cpu`, `running` weit über der Kernzahl → Überbelegung
    (zu viele make-Jobs, `MAKE_J_*`)
  - hoher `psi_io`/`psi_io_full`, viele `blocked` → I/O-Stau (overlayfs
    copy-up, Writeback)
  - ausgewiesen als `*_mittel` (Parallelphase), `*_alle_belegt` und
    `blocked_max`, noch nicht in der Empfehlung
- steal time: Zeit, die der Hypervisor den vCPUs für andere Lasten entzieht.
  Das ist das Einzige, was ein KVM-Gast wie unser Bauhost davon sieht. Sie wird nur
  ausgewiesen (Ergebniszeile, `steal_kerne_*` in `empfehlung.txt`, CSV-Spalte
  `steal`), nicht in die Empfehlung eingerechnet
- **Schreib- und Leselast je Worker** (seit 19.11.2026, `<lauf>.io.csv` und
  `<lauf>.io-top.csv`): Anlass war `26111822bro`. Dort schrieb der Bauhost
  zweimal je eine halbe Stunde 150–160 MB/s bei 6–16 aktiven Kernen, während
  die ersten Key-Schritte liefen, und die Systemwerte sagten nicht, wer
  schreibt.
  - je Sekunde `/proc/<pid>/io` aller eigenen Prozesse, summiert über die
    Session; jeder Worker ist per `setsid` eine, die Statusdatei nennt die PID
  - vollständig auch für kurzlebige Prozesse (`cp`, `ld`, `tar`): Der Kernel
    rechnet die Zähler eines beendeten Kindes beim `wait()` dem Elternprozess
    zu. Geprüft: `dd` in einem inneren `sh` erscheint nach dessen Ende beim
    äußeren, auch über einen User-Namespace hinweg
  - `io.csv`: `epoch,worker,phase,target,domain,lesen_mb_s,schreib_mb_s,verworfen_mb_s,prozesse`;
    `verworfen` = `cancelled_write_bytes` (gelöscht, bevor es auf die Platte
    kam). Zeile `sonst`: alle übrigen Prozesse des Benutzers
  - `io-top.csv`: alle 10 s die fünf stärksten Prozessnamen je Worker. Was
    ein Prozess in seiner letzten Sekunde schrieb, und alles von Prozessen
    unter 1 s Laufzeit, steht beim Elternprozess (meist `make`, `sh`)
  - Haupt-CSV zusätzlich `download`, `dirty_mb`, `writeback_mb`
    (`/proc/meminfo`): hält der Kernel viel ungeschrieben zurück, kommt die
    Plattenlast später als die Schreibzugriffe
  - im Collector-Log zwei Zeilen `io:`, die Summen und die größten
    Schreiber nach Schritt und nach Prozessname
- Ausgewertet **nur** Proben, in denen alle Worker im Imagebau belegt sind
  (Hoch-/Auslaufen sagt nichts über freie Kapazität), mindestens 300 Proben
- Regeln:

| Befund | Empfehlung |
|---|---|
| iowait > 1 Kern im Mittel oder Platte > 50 % | einen Worker weniger |
| CPU < 65 % | einen Worker mehr – oder gleich so viele, dass eine **Welle** wegfällt (T Targets auf W Worker = ⌈T/W⌉ Wellen; 8 Targets: 6 → 8) |
| sonst / zu wenig Proben | unverändert |

- gedämpft ±1 je Lauf, begrenzt auf 1 … Kerne/2
- dazu der **Worker-Verkehr in Erlang** (Einheit nach A. K. Erlang,
  Telefonvermittlung): die mittlere Zahl gleichzeitig belegter Worker über die
  Parallelphase, in `metrics/empfehlung.txt` als `worker_erlang`. Der Kasten am
  Ende des Laufs rechnet ihn unabhängig aus der Zeiten-CSV nach (Schrittzeit
  ÷ Wandzeit). Unser Bauhost mit 6 Workern: erster Lauf 4,6 Erl, zweiter Lauf
  4,9 Erl (Kasten) und 5,0 Erl (Collector). Die beiden unabhängigen
  Rechenwege stimmen also überein
- **Wirksame Worker = min(`WORKERS`, Targets).** Ein Worker baut ein Target
  über alle Domains, mehr gleichzeitige Worker als Targets gibt es also nicht.
  „Alle belegt“ und die Empfehlung beziehen sich auf die wirksamen Worker:
  - Luft → wirksame + 1; eine höhere Konfiguration wird weder gesenkt noch
    weiter hochgezählt
  - liegt die Empfehlung über der Target-Zahl, sagt die Begründung „wirkt
    erst in Läufen mit mehr als N Targets“. So war es beim zweiten Lauf auf dem Buildhost:
    7 Worker bei 6 Targets, gedacht für den Volllauf mit 22
  - `metrics/empfehlung.txt` enthält zusätzlich `targets=` und
    `wirksame_workers=`
  - Der Kasten zeigt „Erl von 6, 7 konfiguriert“, wenn mehr Worker
    konfiguriert als Targets da sind
- nur ein **erfolgreicher** Lauf setzt `metrics/empfehlung.txt`
  (ein an Speichermangel gestorbener Lauf könnte sonst „mehr“ empfehlen)
- `WORKERS=auto` liest sie; ohne Datei `WORKERS_AUTO_START`
- auch seriell nützlich: zeigt vorab, ob sich Parallelbetrieb lohnt

### 7.7 Platzprüfung und Rückfall

- vor dem Lauf, nach Anlegen des Zustands
- Bedarf = Domains × Targets × `SPACE_UNIT_MB` + Targets × `SPACE_TARGET_MB`
  + Worker × (`SPACE_WORKER_BASE_MB` + Domains × `SPACE_WORKER_DOMAIN_MB`)
  + `SPACE_RESERVE_MB`
- bei `--resume` zählen nur noch nicht abgeschlossene Domains
- Ergebnis:
  - reicht für alle Worker → wie konfiguriert
  - reicht nur für weniger → so viele Worker wie passen, laut angekündigt
  - unter 2 → **Abbruch**; der Lauf ist schon angelegt, nach dem Aufräumen
    mit `--resume` weiter. Seriell mit der konfigurierten `BUILD_ORDER` nur
    mit `--force`
  - reicht nicht mal seriell → Abbruch sofort (kostet dann nichts)

### 7.8 Fehler und Abbruch

- Worker scheitert:
  - keine neuen Worker mehr, laufende werden zu Ende gebracht
  - letzte 25 Zeilen seines Logs im Hauptlog, bei voller Platte ausdrücklich genannt
  - sein Overlay bleibt zur Ansicht liegen
  - Abbruch; `--resume` baut nur das Fehlende
- Hauptprozess abgebrochen: jede Worker-Gruppe bekommt TERM, nach 10 s KILL
  (getestet: 80 Prozesse in 1 s weg)
- Übrig gebliebenes `.overlays/<t>/work/work` hat Modus 000 – build.sh räumt es
  beim nächsten Start selbst (`chmod` vor `rm`)

### 7.9 Voraussetzungen und Einrichtung

| Voraussetzung | Prüfen | Abhilfe |
|---|---|---|
| bash ≥ 5.1 (`wait -n -p`) | `bash --version` | |
| util-linux ≥ 2.38 (`unshare --map-user`) | `unshare --version` | |
| Kernel ≥ 5.11 | `uname -r` | |
| overlay-Modul | `grep overlay /proc/filesystems` | `sudo modprobe overlay`, dauerhaft: `echo overlay \| sudo tee /etc/modules-load.d/overlay.conf` |
| unprivilegierte User-Namespaces | `unshare -Urm true` | Ubuntu ≥ 23.10: `kernel.apparmor_restrict_unprivileged_userns=0` (sysctl.d) |
| setsid, flock | | util-linux |

- Die Vorabprüfung macht einen **echten** Overlay-Mount wie die Worker
  (inkl. `rm -rf` + Neuanlegen). Scheitert er oder fehlt ein Werkzeug,
  **bricht der Lauf ab**, mit fetter Warnung samt Abhilfe. Angelegt ist dann
  noch nichts. Mit `--force` baut er stattdessen **seriell**, mit Warnung am
  Anfang und Erinnerung am Ende.
- Das gilt nur, wenn mehr als ein Worker gewollt war (`WORKERS` > 1, auch
  aus `WORKERS=auto`). `WORKERS=1` ist gewollt seriell und braucht kein
  `--force`.
- Die Einrichtung einmal als root, der Build-User selbst braucht keine Rechte.
- Beides dauerhaft einrichten, sonst ist es nach dem nächsten Reboot weg: das
  overlay-Modul über `modules-load.d`, den AppArmor-Schalter in
  `/etc/sysctl.d/99-…` (die `99-` schlägt Ubuntus `10-apparmor.conf`).

### 7.9a Weitere Sites eines Targets: Paketausgabe behalten

Gluons `scripts/clean_output.lua` löscht vor jedem vollen Bau
`bin/targets/<board>/<sub>/packages`. Der zweite Site-Bau eines Targets
(key nach nokey) packte deshalb alle kmods und übrigen nonshared-Pakete neu,
obwohl sie gleich sind (`26112222bro`, ath79-generic: 1036 kmods, 19 von
39 min). `build_site_target` setzt deshalb `NF_KEEP_TARGET_PACKAGES=1`, wenn
die erste Site dieses Targets im Lauf schon gebaut ist; der
FirmwareConfigs-Patch `patches/build/gluon-clean-output-keep-packages.patch`
lässt das Verzeichnis dann stehen. Der erste Bau eines Targets räumt wie
bisher auf. Ohne den Patch ignoriert Gluon die Variable.

Nicht behoben: Einmal je Site-Bau linkt der Kernel neu (10 s bis 3 min).
Gluons `make config` ruft `prepare-tmpinfo` auf, das `tmp/.build` jedes Mal
neu setzt; dann läuft `target/linux`, und `Kernel/CompileModules` löscht
`vmlinux`. Der `.config`-mtime-Patch ändert daran nichts.

### 7.9c Rootfs-Größen (Diagnose)

Nach jedem Bauschritt schreibt `report_rootfs_size` die Größe von
`root.orig-*` und `root-*`, Zahl und Summe der Geräte-Rootfs `target-dir-*`
und die 25 größten Dateien in `root.orig-*` nach
`images/running/buildinfo/rootfs-<template>-<site>-<target>.txt`. Anlass:
mediatek-filogic schrieb in `26112222bro` je Site rund 173 GB mit `cp`,
30 Kopien von `root.orig-mediatek` (`include/image.mk`, `target-dir-%`),
also gut 5 GB je Kopie; ath79 kommt bei ebenso vielen Paketen auf keine
0.5 GB. Nur Diagnose, der Bau läuft weiter.

### 7.9d .config je Bauschritt (Diagnose)

Nach jedem Bauschritt sichert `report_openwrt_config` `openwrt/.config` nach
`images/running/buildinfo/config-<template>-<site>-<target>.txt` und
vergleicht jede weitere Site mit der ersten desselben Targets
(`config-diff-<template>-<site>-<target>.txt`, `diff -u`). Das Log nennt die
Zahl der geänderten Zeilen und wie viele davon nicht `CONFIG_GLUON_SITEDIR`
oder `CONFIG_GLUON_SITE_VERSION` sind. Anlass: Der key-Bau packte in
`26112222bro` socat, linux-firmware, neanderfunk-ddhcpd und
neanderfunk-node-whisperer neu aus, als hätte sich ihre Konfiguration
geändert. Nur Diagnose, der Bau läuft weiter.

### 7.9b Overlay-Prüfung (knapper Flash)

Nach jedem Bauschritt rechnet `check_overlay_headroom` für jedes NOR-Gerät
des Targets aus, wie groß das beschreibbare jffs2-Overlay wird:
Größengrenze aus `bin/targets/<target>/<sub>/profiles.json`
(`file_size_limits.image`, Gluon-Patch „build: include size-limits to
device-metadata“) minus Lage der jffs2-Startmarke `0xdeadc0de` in Gluons
fertigem Sysupgrade-Image (`images/running/<tmpl>/<site>/sysupgrade/`),
aufgerundet auf 64 KB. Zugeordnet wird über den Boardnamen
(`supported_devices` im Metadaten-Anhang des Images und in `profiles.json`);
die OpenWrt-Images selbst löscht Gluons `copy_output.lua` nach dem Kopieren.
NAND-Geräte (UBI, tar), Alias-Links und Geräte ohne Grenze fallen heraus.

- Ausgabe im Log und unter `images/running/buildinfo/overlay-<template>-<site>-<target>.txt`,
  sortiert, mit `WARNUNG` unter `OVERLAY_WARN_KB`.
- Nur Warnung, der Bau läuft weiter.
- Warum 448 KB: jffs2 hält für Schreibzugriffe eine Reserve (Kernel 6.6:
  2 Blöcke plus 2 % der Größe, bei 64-KB-Blöcken und kleinem Overlay
  3 Blöcke = 192 KB), `df` zählt sie als belegt; Gluon belegt nach dem
  Einrichten rund 96 KB; dazu Platz, damit jffs2 beim Schreiben aufräumen
  kann. Am Gerät bestätigt ist die Grenze noch nicht (Messung im laufenden Betrieb steht aus).
- Die Grenze ist OpenWrts `IMAGE_SIZE`; wo die kleiner ist als die
  Partition (z. B. UniFi AP), liegt der Wert etwas zu niedrig, also auf der
  sicheren Seite.
- Anlass: Gluon 2025.1, Archer C6 v2 256 KB, UniFi AP 192 KB Overlay
  (30.09.2026).

### 7.10 Build-Monitor

`scripts/build-top` zeigt einen laufenden Lauf live im Terminal, im
Stil von btop: Kästen, scrollende Graphen, passt sich der Terminalgröße an.
Nur Python-Standardbibliothek (ab 3.12, also Ubuntu 24.04), keine
Zusatzpakete.

```
scripts/build-top                      # auf dem Buildhost: aktuelles Verzeichnis oder letzter Lauf
scripts/build-top --dir /pfad/zum/konfigurationsverzeichnis
scripts/build-top --url https://<spiegel>/<images-verzeichnis>
scripts/build-top --once --size 160x50 # ein Bild auf stdout
```

- Kopf: Release, Phase, ETA, Laufzeit, Umfang, Worker, Erlang,
  Fortschrittsbalken
- CPU (belegte Kerne, lokal auch je Kern), PSI und Speicher (Dirty,
  Writeback), Schreibrate und %util der Platte, belegte Worker
- Worker: Target, Domain, Schrittzeit gegen das Mittel, Fortschritt, Rest,
  letzte Logzeile
- Matrix Domains × Targets (fertig / läuft / offen), zuletzt fertige
  Schritte mit Dauer
- ETA mit Datum (`TT.MM. HH:MM`). Je Target zählt der erste Schritt
  (Toolchain, Kernel, Pakete) eigen, jeder weitere mit dem Median der
  Folgeschritte: aus diesem Lauf, sonst aus dem vorigen, sonst aus allen
  Targets. Verteilt auf die Worker wie die Warteschlange (längste zuerst).
  Hintergrund: Im Lauf 26091920sta kostete der erste Schritt das 2- bis
  6-fache der folgenden; das frühere Mittel über alle Schritte lag bei 18 %
  Fortschritt bei 42,8 h statt tatsächlich 26,2 h, die jetzige Rechnung bei
  29,9 h. Sie liegt weiter 10 bis 20 % zu hoch, weil auch die Folgeschritte
  im Lauf noch billiger werden.
- Tasten: `q` Ende, `+`/`-` Intervall (Standard 2 s, aus der Ferne 5 s),
  Leertaste sofort neu
- Lokal kommen CPU, PSI, Speicher und Platte aus `/proc`, aus der Ferne aus
  dem Collector-CSV (per HTTP Range). Aus der Ferne fehlen die Logzeilen
  der Worker, und Schrittzeiten gibt es erst nach dem ersten Domainwechsel
  eines Workers.

---

## 8. Messwerte und Abschätzungen

### 8.1 Kostenstruktur (Bauhost, seriell, 22 Targets)

| Posten | Zeit |
|---|---|
| Sockel (prepare mit Reset + Clean, Paketkompilierung) | ~170 min |
| erste Domain gesamt | **264 min** |
| jede weitere Domain | **93–95 min** |
| Images je Domain | 448 (306 sysupgrade, 124 factory, 18 other) |
| je Image | ~12,6 s |

- `make clean` nur einmal je Lauf – „zu viele make clean“ trifft nicht zu.
- Domainwechsel kompiliert **kein** Paket (nur `gluon-site` hängt an der Site).
- Domainwechsel, gemessen an ramips-mt7621:

| Anteil | Zeit |
|---|---|
| `target/linux/install` (Images) | 37,6 s |
| `target/linux/compile` (Kernel-Recheck ohne Änderung) | 21,4 s |
| `package/kernel/linux/compile` | 4,3 s |
| übrige Pakete zusammen | ~5 s |

### 8.2 Hosts

| | Bauhost | lokaler Messplatz |
|---|---|---|
| CPU | Xeon E5-2698 v4, KVM-Gast 2×18 vCPU, numa | Ryzen 9 5950X, 32 Threads (WSL2) |
| RAM | 118 GB | 31 GB |
| Platte | virtio-scsi-single, iothread, ZFS-Mirror 2× PM983, ext4 im Gast | NVMe |

### 8.3 Auslastung (Bauhost, seriell)

| Phase | aktive Kerne (Mittel) | Median | Auslastung | Platte |
|---|---|---|---|---|
| prepare | 1,1 von 36 | | 3 % | IOPS-Spitzen bis 12.400 |
| erste Domain | 14,4 | 5,6 | 40 % | Schreiben bis 1599 MB/s, %util p95 100 |
| Folgedomain | | 1,3 | **8 %** | |

- **bimodal**: lange serielle Strecken, kurze Vollastphasen → deshalb
  versetzter Worker-Start.
- Engpass ist **Parallelität, nicht IO** (lokal iowait ~0, 130 Schreib-IOPS).
- Mehr Kerne helfen seriell nicht, die serielle Arbeit bleibt gleich lang.

### 8.4 Overlay, Docker, Host (lokal, ramips-mt7621)

| Variante | Domain 2 | Lauf |
|---|---|---|
| Host direkt (2 Geräte) | 86 s | 339 s |
| Docker direkt (2 Geräte) | 77 s | 268 s |
| Docker + Kernel-overlayfs (2 Geräte) | 79 s | 279 s |
| Host + fuse-overlayfs | gescheitert | |
| Host direkt, **alle** Geräte | 219–241 s | |
| Overlay, **alle** Geräte | 224–238 s | |

- Overlay-Overhead bei vollem Gerätesatz **nicht messbar**.
- Overlay mounten 0,00 s, verwerfen ~3 s (3 GB, ~70.000 Dateien).
- Docker ~10 % schneller als Host – ungeklärt (Vermutung: andere
  Host-Werkzeuge), keine Grundlage für eine Umstellung.
- x86-64 nicht gemessen (fast alle Targets sind crosscompiled).

### 8.5 Platzbedarf

| Posten | Größe |
|---|---|
| je Domain × Target | ~250 MB (Images ~185, Pakete ~35, Log gepackt ~1, Luft) |
| gemessen, 6 große Targets (8.7, Lauf 2) | **~430 MB**: 23,3 GB für 54 Bauschritte (Images 21,8 GB, opkg 1,3 GB, Pakete 216 MB, Logs 19 MB) |
| upperdir je Worker | 2,8 GB erste Domain, +0,2 GB je weitere |
| golden tree | einmal, gemeinsam (lowerdir) |
| Beispiel 96 Varianten × 22 Targets | ~530 GB Ausgabe |
| Beispiel 6 Worker × 86 Domains | ~6 × 20 GB upperdir, zeitweise |

- `SPACE_UNIT_MB` ist ein Mittel über alle 22 Targets. Ein Lauf nur mit den
  großen Targets (x86-64, mediatek-*, ramips-mt7621) braucht je Schritt fast
  das Doppelte. Die Platzprüfung unterschätzt ihn also und fängt das nur über
  `SPACE_RESERVE_MB` ab. Genauer wäre eine Größe je Target (offen, Kapitel 9).

### 8.6 Laufzeit-Abschätzung

Stand der Single-Domain-Zeit (bis November 2026, bis zu 86 Bauzeilen). Seit
18.11.2026 gibt es nur noch zwei Bauzeilen (Multidomain mit und ohne
SSH-Schlüssel); zum Vergleich der Lauf `26122000bro`: 2 Domains × 11 Targets
in 2 h 54 min mit 4 Workern.

- seriell: **170 + D × 94 min**
- parallel: **264 + (D − 1) × 94 / F min** (golden tree + Rest verteilt)
- **F ist nicht W.** Gemessen auf dem Bauhost mit W = 6 (8.7): **F = 2,7–2,8**.
  Ein Schritt dauert unter Last 1,7× so lange wie seriell, und im Mittel sind
  4,6–4,9 der 6 Worker belegt: F ≈ Erl ÷ 1,7.
- Mit 22 Targets ist F eher größer: Die Warteschlange bleibt länger voll, der
  Auslauf ungleich großer Targets fällt weniger ins Gewicht. Obergrenze mit
  6 Workern, alle belegt: 6 ÷ 1,7 ≈ 3,5.

| Domains | seriell | parallel, W = 6, F = 2,8 (gemessen) | F = 3,5 (Obergrenze) |
|---|---|---|---|
| 4 (broken) | ~9,1 h | ~6,1 h | ~5,7 h |
| 43 | ~70 h | ~28 h | ~23 h |
| 86 (stable voll) | ~138 h (5,7 Tage) | ~52 h | ~42 h |

- Bei wenigen Domains dominiert der golden tree (4,4 h), der Parallelbetrieb
  zahlt sich erst ab vielen Domains richtig aus.
- Passt der golden-Fingerabdruck beim nächsten Lauf, entfällt der Neuaufbau –
  dann sind es nur noch **D × 94 / F** plus Abschluss (Beispiel 86 Domains:
  ~48 h mit F = 2,8, ~38 h mit F = 3,5).
- Die frühere Schätzung mit F = W (86 Domains ~27 h) war zu optimistisch.

### 8.7 Parallelläufe auf dem Bauhost (gemessen)

#### Lauf 1 (10.09.2026)

`domains-broken.conf` mit 5 Domains × 6 Targets (ath79-generic, ath79-nand,
mediatek-filogic, mediatek-mt7622, ramips-mt7621, x86-64), `WORKERS=6`,
Stand `111be7c`. Vergleich: serieller Lauf mit denselben 6 Targets am selben
Tag (3 Domains, 143 min).

| Phase | parallel | seriell (Vergleich / Hochrechnung) |
|---|---|---|
| prepare (mit Reset + Clean) | 14 min | ~14 min |
| erste Domain (golden tree, 6 Targets nacheinander) | 66 min | 65 min |
| 4 Folgedomains (24 Bauschritte) | **41 min** Wandzeit | ~112 min (4 × 27–29 min) |
| finalize, 5 Domains | 1 min | 1 min |
| **ganzer Lauf** | **124 min** | **~193 min** |

- Folgedomains **2,7× schneller**, ganzer Lauf 1,6× – bei nur 6 Targets
  dominiert der golden tree. Mit 22 Targets und vielen Domains wiegt er
  entsprechend weniger.
- Ein Bauschritt dauert unter Last im Mittel 475 s statt ~280 s seriell
  (1,7× langsamer), dafür laufen im Mittel 4,6 gleichzeitig (Schrittsumme
  190 min in 41 min).
- Die Worker brauchten je 30–35 min (ein Target über 4 Domains, x86-64 am
  längsten). Der Startversatz (`WORKER_START_DELAY` 60 s × 5 Worker) kostet
  davon ~5 min – spürbar, wenn es kaum mehr Targets als Worker gibt.
- Collector: keine Auswertung, 0 von 6887 Proben galten als „alle Worker
  aktiv“ – Fehler, der Hauptprozess blieb auf Status „golden“ stehen
  (behoben in `1f2b3ae`).

#### Lauf 2 (11.09.2026, `26091100bro`)

`sites.nefall.bro`, 9 Domains × dieselben 6 Targets, `WORKERS=6`, Stand
`69eefea`. Die Werte stammen aus dem Kasten am Laufende und der Zeile des
Collectors.

| Phase | parallel | seriell (hochgerechnet wie Lauf 1) |
|---|---|---|
| prepare | 13 min | ~14 min |
| golden tree + finalize | ~71 min (Rest aus 163 − 13 − 79) | ~67 min |
| 8 Folgedomains (48 Bauschritte) | **79 min** Wandzeit | ~224 min (8 × 28 min) |
| **ganzer Lauf** | **163 min** (2 h 43 min) | **~305 min** |

- Folgedomains **2,8× schneller**, ganzer Lauf 1,9×.
- **Skaliert linear.** Doppelt so viele Folgeschritte wie in Lauf 1 (48 statt
  24) kosten fast genau doppelt so viel Wandzeit (79 statt 41 min, 9,9 statt
  10,3 min je Domain). Hochlaufen und Auslauf fallen weniger ins Gewicht.
- Worker: **4,9 Erl** (Kasten, aus der CSV) bzw. **5,0 Erl** (Collector, aus
  1-s-Proben) von 6, gegen 4,6 in Lauf 1. Schritt unter Last im Mittel
  ~480 s (4,9 × 79 min ÷ 48), also wieder 1,7× langsamer als seriell.
- Collector: 8513 Proben, davon 2632 (31 %) mit allen 6 Workern belegt. In
  diesen Proben: **CPU 46 %**, iowait 0,52 Kerne, Platte 11 % → Empfehlung
  **7 Worker**. Weder Platte noch CPU sind der Engpass.
- Warum ein Schritt trotzdem 1,7× langsamer wird, ist offen (Kapitel 9).
  CPU und Platte zeigen es nicht. Denkbar sind kurze gleichzeitige
  Plattenspitzen, die im Mittel verschwinden, sowie Speicherbandbreite, NUMA
  oder ein niedrigerer Turbo-Takt bei vielen aktiven Kernen.
- Ausgabe: **2556 Images** (284 je Domain: 192 sysupgrade, 89 factory,
  3 other), **23,3 GB**. Das sind ~430 MB je Bauschritt, deutlich mehr als
  `SPACE_UNIT_MB` (8.5). Danach 780 GB frei.
- **Der golden tree ist jetzt der größte Posten**: 71 von 163 min (44 %),
  seriell über die 6 Targets.

#### Lauf 3 (11.09.2026, `26091115bro`)

`domains-broken.conf`, 4 Domains × **8 Targets** (dazu ath79-mikrotik und
x86-generic), `WORKERS=6`. Die Auswertung stammt erstmals aus `buildinfo/`.

| Phase | Dauer |
|---|---|
| prepare | 17 min |
| golden tree (8 Targets seriell) | 88 min |
| 3 Folgedomains (24 Schritte) | 44 min Wandzeit |
| **ganzer Lauf** | **151 min** |

- **Nur 4,1 Erl, weil die Warteschlange am Ende leerläuft.** 8 Targets auf
  6 Worker ergeben zwei Wellen:

  | Targets | Start | Ende |
  |---|---|---|
  | ath79-generic … ramips-mt7621 | 0'–5' | 25'–31' |
  | x86-generic, x86-64 | 26' | 44' |

  In der zweiten Welle laufen 13–18 min lang nur 2 Worker.
- **Der Faktor 1,7 je Schritt ist direkt sichtbar:** Die x86-Schritte
  brauchen unter voller Last etwa 7 min, allein etwa 5 min.
- steal 0,05 Kerne, im Maximum 1: Der Hypervisor war nicht die Ursache.
- **Die Empfehlung „+1“ (7) passt hier nicht.** Mit 8 Targets bleibt es bei
  zwei Wellen, in der zweiten liefe ein Target allein. 8 Worker ergäben
  eine Welle (geschätzt ~30 min statt 44).
- **Der golden tree macht 58 % der Laufzeit aus.** Bei wenigen Domains ist
  er der größte Hebel.

#### Lauf 4 (11.09.2026, `26091118bro`): `-j` geteilt, längste zuerst

5 Domains × 8 Targets, `WORKERS=6`, erstmals mit `-j 12` je Worker, mit der
Warteschlange nach Dauer und mit PSI im Collector.

| | Lauf 3 | Lauf 4 |
|---|---|---|
| golden tree | 88 min | 91 min |
| Parallelphase | 44 min / 24 Schritte | 58 min / 32 Schritte |
| je Folgedomain | 14,7 min | **14,5 min** |
| Schritt unter Last | ~7,5 min | ~7,3 min |
| Erlang | 4,1 | 4,0 |
| PSI cpu (Mittel / alle belegt) | – | **2 % / 4 %** |
| PSI io (Mittel / alle belegt) | – | 6 % / 9 %, blockiert max 37 |
| running im Mittel | (`r` bis 95 in der Stichprobe) | 12,6 |

- **Die `-j`-Teilung beseitigt den Wettstreit um die CPU**, macht die
  Schritte aber kaum schneller. Die CPU war also nicht die Ursache des
  Faktors 1,7. Übrig bleibt I/O: PSI io 9 % bei voller Belegung, Platte p95
  84 %. Die Kandidaten sind overlayfs copy-up und Writeback.
- **Die Reihenfolge nach Dauer greift:** filogic, ramips, ath79-generic,
  mikrotik, mt7622, nand, x86-64, x86-generic, genau die Dauern aus Lauf 3.
  Bei ähnlich langen Targets hilft sie gegen die zweite Welle aber nicht:
  Die x86-Targets liefen wieder ~20 min zu zweit.
- **Die Empfehlung ist jetzt 8** („1 statt 2 Wellen“). Nächster Versuch:
  `WORKERS=8`.
- Mögliche nächste Stufe gegen I/O: die upperdirs der Worker auf tmpfs
  (Bauhost: 113 GB RAM, 8 Worker ~25 GB). Das braucht user-xattrs auf
  tmpfs, hängt also vom Kernel ab.

#### Lauf 5 und 6 (12.09.2026, `26091123bro` und `26091206bro`): Wiederholung

Beide Läufe mit denselben 9 Domains × 9 Targets (dazu mpc85xx-p1020) und
`WORKERS=6`. Lauf 5 lief nach einem Netzausfall per `--resume` weiter.

| | Lauf 5 | Lauf 6 |
|---|---|---|
| ganzer Lauf | 229 min (ab Resume) | 247 min |
| golden tree | 82 min (7 von 9 Schritten) | 100 min |
| Parallelphase | 126 min / 72 Schritte | 125 min / 72 Schritte |
| je Folgedomain | 18,0 min | 17,8 min |
| Erlang (Kasten / Collector) | 4,50 / 4,67 | 4,47 / 4,56 |
| ≤ 3 Worker belegt | 40 min | 45 min |

- **Wiederholbar:** Auf Laufebene weichen die Werte um ~1 % ab, je Target
  die mittlere Schrittzeit bis ±10 % (ath79-generic 648 gegen 595 s).
- **Zwei Wellen, wie erwartet:** LPT legt die drei kürzesten Targets
  (mt7622, x86-generic, p1020) in die zweite Welle; die läuft trotzdem ~50 min
  mit höchstens 3 Workern.
- **Untergrenze der Parallelphase ist das längste Target:** ath79-generic,
  86–95 min. Mit 9 Workern in einer Welle ginge die Phase bestenfalls von
  125 auf ~90 min herunter, sofern der Faktor 1,7 nicht wächst.
- Empfehlung in beiden Läufen **9** („1 statt 2 Wellen“). Gemessen ist das
  noch nicht, beide Läufe hatten `WORKERS=6`.
- Der englische Bericht [`parallel-builds/`](parallel-builds/) fasst die
  Messungen zusammen und enthält die Rohdaten der Läufe 3–7.

#### Lauf 7 (12.09.2026, `26091213bro`): 9 Worker, eine Welle, golden wiederverwendet

48 Domains × 9 Targets = 432 Bauschritte, `WORKERS=auto` → 9 Worker, ohne
Pull nach Lauf 6 gestartet.

| | Lauf 7 |
|---|---|
| ganzer Lauf | 562 min (9 h 22 min) |
| prepare / golden tree | 0 / 0 min (Fingerabdruck passte) |
| Parallelphase | 550 min / 432 Schritte |
| je Folgedomain / je Variante | 14,9 / 11,5 min (Lauf 5/6: 17,9 / 15,7) |
| Erlang (CSV) | 7,2 von 9 |
| mittlerer Schritt | 549 s (Lauf 5/6: 465–472 s) |
| alle 9 Worker belegt | 274 min, CPU dabei 54 % |

- **golden-Wiederverwendung wirkt:** kein prepare, kein golden-Schritt, der
  Lauf besteht nur aus Parallelphase und finalize (11 min).
- **Eine Welle:** 47 statt 35 Schritte pro Stunde (+36 %) gegenüber 6
  Workern. Jeder Schritt wird dabei länger (549 statt ~470 s).
- **Schwanz:** Die acht kürzeren Targets waren zwischen Minute 423 und 492
  fertig, ath79-generic lief die letzten 58 min allein.
- **Schrittdauer hängt an der Zahl gleichzeitiger Worker:** relativ zur
  Volllast 0,92 (7 Worker), 0,82 (5), 0,70 (4), 0,59 (2), **0,54 (1)**.
  ath79-generic: ~12,3 min je Schritt mit 9 Workern, 6,7 min allein. Die
  Raumtemperatur am Rack blieb dabei konstant bei 32,3 °C, ein Abend-Effekt
  ist es also nicht. Kandidaten bleiben Takt (Temperaturzone 0 des Hypervisors
  unter Last bei 88–89 °C) und Platte (util p95 92 %).
- Collector-Empfehlung **10**; wirkt erst bei mehr als 9 Targets. Nächster
  Hebel wäre ein zweiter Worker für ath79-generic (Domains oder Geräte
  teilen), ungetestet.

### 8.8 Multidomain (Einordnung)

- Kosten hängen an der **Zahl der Images**, nicht an der Zahl der Domains darin.
- Gewinn nur, wenn Varianten wegfallen: eine setupmode-Firmware statt 43,
  key-Firmwares bleiben einzeln.
- stable: 86 → 44 Varianten (~66 h seriell gespart); broken (> 90 % key):
  praktisch kein Gewinn.
- Entschieden 18.11.2026: nur noch Multidomain, eine Firmware mit und eine
  ohne SSH-Schlüssel. Geräte mit 4 MB Flash baut Gluon 2025.1 ohnehin nicht
  mehr, sie bleiben auf der Gluon-2021.1-Linie.

---

## 9. Grenzen und offene Punkte

- Parallelbetrieb läuft seit September 2026 regulär (Läufe in 8.7 und
  `docs/parallel-builds/data/`).
- **Größter Posten bei wenigen Domains ist jetzt der golden tree** (Lauf 2:
  44 % der Laufzeit, seriell über die Targets). Nächster Hebel, falls es sich
  lohnt: dessen Targets verteilen. Das ist nicht trivial, weil alle in
  denselben lowerdir bauen.
- Ein Bauschritt wird unter Last 1,7× langsamer, obwohl CPU (46 %) und Platte
  (11 %) Luft zeigen. Stichprobe während Lauf 3 (11.09. ~17:20, 6 Worker,
  8 Targets): Load 48 bei 22 % CPU. vmstat: `r` zwischen 13 und 95 (!),
  `sy` bis 30 %, `wa` ~1 %. PSI io `full` avg300 23 %, avg10 0,4 %; PSI cpu
  `some` avg300 12 %. Es gibt also beides in Schüben: CPU-Überbelegung (jeder
  Worker baut mit `-j` = Kerne × 2) und I/O-Stau. Der Collector misst das
  seit der PSI-Erweiterung je Lauf. Die Ursache ist nicht gemessen. Der Bauhost ist ein
  KVM-Gast; andere Lasten auf dem Hypervisor sieht der Gast nicht, sie
  erklären also einen Teil der Streuung zwischen Läufen. Einsehen ließe
  sich das, am Ergebnis ändert es aber wenig. Von innen sichtbar ist nur die
  steal time; in Lauf 3 lag sie bei 0,05 Kernen (8.7), der Hypervisor war
  also nicht die Ursache.
- `SPACE_UNIT_MB` als Mittel über alle Targets unterschätzt Läufe mit großen
  Targets (8.5). Eine Größe je Target wäre genauer.
- Nach Lauf 3 umgesetzt und ab Lauf 4 gemessen (8.7): Empfehlung nach Wellen
  (7.6), die längsten Targets zuerst und `-j` je Worker geteilt (7.2). Zum
  Vergleich stellt `MAKE_J_VAL=72` das alte `-j` wieder her.
- Log eines gescheiterten Schritts geht beim `--resume` verloren
  (liegt ungepackt in `assembled/`).
- Abschluss aller Domains erst am Ende des Parallellaufs – die Site-Verzeichnisse
  (Manifest, `build.log.gz`) erscheinen spät, die Target-Logs aber schon früher.
- Laufzeit-Abschätzung 8.6 beruht auf dem gemessenen Faktor F mit 6 Targets;
  der Volllauf `26091920sta` (20 Targets) liegt in
  `docs/parallel-builds/data/release-26091920sta/`.

## Release-Name nur einmal (seit 18.11.2026)

Vor dem Bau prüft `release_name_check`, ob der Release-Name (SBRANCH) schon
vergeben ist: in einem fertigen Lauf unter `images/` (nicht `images/running`)
oder in einem veröffentlichten Manifest unter `RELEASE_CHECK_URL`. Dann bricht
der Bau ab, auch bei `SBRANCH_MODE=fixed`. Bei `--resume` entfällt die Prüfung.
Anlass: Ein Multi-Domain-Testbau lief unter dem Namen eines ausgerollten
Single-Domain-Stands, weil `SBRANCH_FIXED` in einer liegengebliebenen
`build.local.conf` stand.

Ausnahme für den seltenen Nachbau eines vergessenen Targets, nur auf der
Kommandozeile: `REBUILD_EXISTING_RELEASE=1 ../ParallelBuildsystem/build.sh ...`. Auch dann muss
jede Variante des Baus (site_code aus `templates/<T>/site.conf`, Zweig aus der
sites-Datei) im veröffentlichten Stand vorkommen; ein Multi-Domain-Bau unter
dem Namen eines Single-Domain-Stands bleibt gesperrt. Kopf und Abschlussbericht
nennen den Nachbau. Welche Targets im Feldstand fehlen, prüft build.sh nicht:
hochladen nur die fehlenden, nie ein veröffentlichtes Image überschreiben.

Test: `tests/release-name-check.sh` (lokaler HTTP-Server, 13 Fälle und die Nachbau-Notiz).

