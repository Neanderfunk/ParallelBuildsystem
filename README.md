# ParallelBuildsystem

`build.sh` baut für jede Domain (Site-Variante) und jedes Target die
Gluon-Images, signiert die Manifeste mit dem Buildbot-Schlüssel und legt neben
jedem Ergebnis ab, woraus es entstanden ist (`site/build-info.txt`).

Mit `WORKERS` ab 2 bauen mehrere Targets parallel, jedes in einem
Kernel-overlayfs über einem gemeinsamen Baum (**golden tree**), ohne root und
ohne Docker. Vorgabe ist `WORKERS=1`, also seriell.

Im Einsatz bei Freifunk im Neanderland (Neanderfunk) für Gluon v2025.1.x.

- [`docs/build-sh.md`](docs/build-sh.md): alle Optionen, Dateien und Fallen
- [`docs/sites-datei.md`](docs/sites-datei.md): die 33 Felder der Sites-Datei
- [`docs/parallel-builds/`](docs/parallel-builds/): Messbericht (englisch)

## Erster Bau

Zum Prüfen, ob der eigene Rechner taugt: ein Target aus der Konfiguration von
Neanderfunk, unverändert.

1. Abhängigkeiten installieren, siehe [Voraussetzungen](#voraussetzungen).
2. Beide Repos nebeneinander holen:

   ```
   git clone https://github.com/Neanderfunk/ParallelBuildsystem
   git clone -b v2025.1.x https://github.com/Neanderfunk/FirmwareConfigs
   cd FirmwareConfigs
   ```

3. Ein Target bauen, hier `x86-64`:

   ```
   ../ParallelBuildsystem/build.sh --detach build.conf targets.conf domains-multi-bro.conf x86-64
   ```

   Den Gluon-Baum (`gluon/`) legt `build.sh` dabei selbst an. Es entstehen
   zwei Varianten: `ffnef-multi` und `ffnef-multi-key` (mit den SSH-Schlüsseln
   von Neanderfunk).

4. Die fertigen Images liegen unter
   `images/images-<epoch>/multidomain/<variante>/`, dort in `sysupgrade/` und
   `factory/`.

| Gemessen von frischen Klonen | |
|---|---|
| Dauer | 51 min, davon 13 min Vorbereitung |
| Platz | 25 GB, fast alles im Gluon-Baum; 30 GB frei halten |
| Rechner | 32 Threads, 32 GB RAM, gebaut mit `MAKE_J_VAL=16` |

Jedes weitere Target braucht zusätzlich Platz und Zeit. Bricht der Lauf ab,
denselben Befehl mit `--resume` wiederholen.

Die Images gehören zum Netz von Neanderfunk und tragen dessen Schlüssel. Für
eigene Firmware braucht es ein eigenes Konfigurationsverzeichnis, siehe die
nächsten Abschnitte und [`docs/sites-datei.md`](docs/sites-datei.md).

## Aufbau: Buildsystem und Konfiguration getrennt

Dieses Repo enthält nur das Buildsystem. Was eine Community ausmacht, liegt
in einem eigenen **Konfigurationsverzeichnis**, aus dem `build.sh` aufgerufen
wird. Dort entstehen auch der Gluon-Baum und die Images:

```
community-config/            <- Arbeitsverzeichnis, eigenes Repo
  build.conf                    wie gebaut wird
  targets.conf                  welche Targets
  domains.conf                  welche Domains aus der sites-Datei
  sites.<name>                  eine Zeile je Domain und Variante
  templates/<name>/             Site-Templates (site.conf, modules,
                                image-customization.lua, prepare.sh, i18n/)
  patches/                      eigene Patches, von prepare.sh angewendet
  buildkeys/                    Signier- und SSH-Schlüssel
  gluon/ images/ assembled/     entstehen beim Bauen
ParallelBuildsystem/         <- dieses Repo, irgendwo daneben
```

```
cd community-config
../ParallelBuildsystem/build.sh --detach build.conf targets.conf domains.conf
```

Die Namen der drei Dateien sind frei wählbar, in FirmwareConfigs heißt die
dritte `domains-multi-bro.conf`. Ein Target hinter den drei Dateien (etwa
`x86-64`) baut nur dieses, für den ersten Versuch genügt das.

`--detach` startet den Lauf in einer tmux-Sitzung und verbindet sofort; ein
Lauf dauert Stunden und soll nicht an der SSH-Sitzung hängen.

Ein vollständiges, im Betrieb genutztes Konfigurationsverzeichnis ist
[Neanderfunk/FirmwareConfigs](https://github.com/Neanderfunk/FirmwareConfigs):
Templates mit Platzhaltern, `prepare.sh` in zwei Phasen, Patch-Repos über die
Pin-Datei `templates/common/patchrepos`. In [`examples/`](examples/) liegen die
drei Konfigurationsdateien und eine Sites-Datei mit einer Zeile. Sie zeigen
die Form und erklären jede Einstellung. Allein lauffähig sind sie nicht:
`templates/`, `patches/` und `buildkeys/` gehören ins eigene
Konfigurationsverzeichnis. Zum Ausprobieren einen Klon von FirmwareConfigs mit
dessen eigenen Dateien nehmen, der Weg steht dort im README unter „Einrichten“.

## Voraussetzungen

- Die Abhängigkeiten von Gluon (siehe Gluons
  [Getting Started](https://gluon.readthedocs.io/en/v2025.1.x/user/getting_started.html)), dazu
  `ecdsautils` (signiert die Manifeste), `lua5.1`, `python3` (Collector und
  Overlay-Prüfung nach dem Bau; ohne läuft der Bau mit einer Warnung weiter),
  `rsync`, `tmux` oder `screen` für `--detach`, `curl` für
  `RELEASE_CHECK_URL`.
- Gluon 2025.1 (OpenWrt 24.10) braucht zusätzlich `clang` und `llvm` für
  BPF; die volle Liste steht in der README von FirmwareConfigs. Für Gluon
  2023.2 (OpenWrt 23.05) galt: Host-Compiler bis GCC 13.
- Parallelbetrieb (`WORKERS` ab 2) braucht rootless Kernel-overlayfs: Linux ≥ 5.11,
  util-linux ≥ 2.38, bash ≥ 5.1; unter Ubuntu ≥ 23.10 zusätzlich
  `kernel.apparmor_restrict_unprivileged_userns=0`. Fehlt es, bricht
  `build.sh` ab; seriell baut es dann nur mit `--force` oder `WORKERS=1`.
- `build.sh` prüft vorab die eigenen Werkzeuge, die Schlüssel und den
  Parallelbetrieb und nennt alles Fehlende auf einmal. Die Abhängigkeiten von
  Gluon und OpenWrt prüft es nicht.

## Bekannte Grenze: erster Bau eines Targets

Der erste Bau eines Targets (golden tree, Toolchain und Host-Werkzeuge noch
nicht gebaut) läuft mit voller Parallelität (`make -j`). OpenWrt ist dabei
nicht frei von Race Conditions: Ab und zu scheitert ein Paket, weil ein
anderer Job dieselbe Datei in `staging_dir/` gerade schreibt. Beobachtet am
27.09.2026 unter Gluon 2025.1 bei x86-64: das Paket `perl` (kommt über
Gluons `ALL_NONSHARED`) fand `ExtUtils/Liblist/Kid.pm` des Host-perl halb
geschrieben vor. Gluon v2023.2.x baute perl deshalb seriell; für 2025.1 holt
Neanderfunk das mit `gluon-patches-fixes` `bugfixes/perl-no-parallel` nach.

Abhilfe: den Lauf mit `--resume` fortsetzen, der zweite Versuch findet die
fertigen Dateien vor. Scheitert dasselbe Paket an derselben Stelle erneut,
ist es kein Zufall mehr und gehört untersucht.

Das ist ein bewusster Tradeoff: Ein erster Bau mit `-j1` wäre stabiler, aber
um ein Vielfaches langsamer. Spätere Bauschritte auf dem fertigen golden tree
betrifft das kaum, dort ist die Toolchain schon da.

## Herkunft und Lizenz

Herausgelöst aus Neanderfunk/FirmwareConfigs (bis September 2026
Neanderfunk/firmware) mit der vollständigen Git-Geschichte der betroffenen
Dateien; die Autorenschaft steht dort je Commit.

Lizenz: GNU AGPLv3 (siehe `LICENSE`), wie im Kopf von `build.sh`. Fremde
Teile: `esign` geht auf Gluons `contrib/sign.sh` zurück, `tests/site_config.lua`
enthält json4lua (Quelle im Dateikopf); für sie gilt die Lizenz ihrer Herkunft.
