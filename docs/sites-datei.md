# Die Sites-Datei: 33 Felder je Zeile

Eine Zeile je Variante, Felder durch Tab oder Leerzeichen getrennt. Zeilen mit
`#` am Anfang und Leerzeilen zählen nicht. Welche Datei gilt, steht als
`SITES_FILE` in `domains.conf` (siehe [`build-sh.md`](build-sh.md), 3.4). Ein
Beispiel liegt in [`examples/sites.example`](../examples/sites.example).

`build.sh` kopiert `templates/<TEMPLATE_NAME>/` nach
`assembled/<TEMPLATE_NAME>/<SITE_CODE>/` und ersetzt dort in allen Dateien die
Platzhalter durch die Werte der Zeile. Ein Feld wirkt also nur, wenn das Template
seinen Platzhalter enthält. Alle 33 Felder müssen trotzdem dastehen.

- **Leerzeichen in Namen als `_` schreiben.** In den mit (\_) markierten Feldern
  macht `build.sh` daraus wieder Leerzeichen.
- **Kein `;`, `&` oder `\` in den Werten**, die Ersetzung läuft über `sed`.
- Der Platzhalter `SBRANCH` (Versionsname des Laufs) kommt nicht aus der
  Sites-Datei, ist im Template aber auch erlaubt.

## Immer nötig

| Nr. | Feld | Platzhalter | Beispiel | Bedeutung |
|---|---|---|---|---|
| 1 | `RELBRANCH` | `RELBRANCH` | `broken` | Autoupdater-Branch, bestimmt auch das Manifest |
| 2 | `GLUONBRANCH` | `GLUONBRANCH` | `v2025.1.x` | Branch von Gluon |
| 3 | `TEMPLATE_NAME` | | `multidomain` | Verzeichnis unter `templates/`, darüber wählt `DOMAINS_INCLUDE` aus |
| 4 | `SITE_CODE` | `SITECODE` | `ffnef-multi` | Name der Variante, auch im Ausgabepfad |
| 31 | `KEY_FILE_SIGN` | `KEYFILESIGN` | `multidomain.signkeys` | Datei unter `buildkeys/`: öffentliche Schlüssel, deren Signaturen der Autoupdater annimmt |
| 32 | `KEY_FILE_SSH` | `KEYFILESSH` | `ffnef.nokeys` | Datei unter `buildkeys/`: SSH-Schlüssel im Image. Ohne Schlüssel: eine Datei mit der einen Zeile `'',` |

Den Inhalt der beiden Schlüsseldateien setzt `build.sh` unverändert ein. Er muss
an der Stelle im Template gültiges Lua ergeben, also Zeilen wie
`'<schlüssel>',`.

## Werte der Domain

| Nr. | Feld | Platzhalter | Beispiel | Bedeutung bei Neanderfunk |
|---|---|---|---|---|
| 5 | `DOMAIN_NR` | `DOMAINNR` | `25` | Nummer der Domain |
| 6 | `SITE_SMALL` | `SITESMALL` | `hvb` | Kürzel, klein |
| 7 | `SITE_BIG` | `SITEBIG` | `HVB` | Kürzel, groß, Anfang des Hostnamens |
| 8 | `FF_PREFIX` | `FFPREFIX` | `ff` | erster Teil von `ffnef` |
| 9 | `META_PREFIX` | `METAPREFIX` | `nef` | zweiter Teil von `ffnef` |
| 10 | `MESH_SID` | `MESHSSID` | `hvb-mesh` | ID des 802.11s-Mesh |
| 11 | `DOMAIN_NAME` (\_) | `DOMAINNAME` | `Halteverbot` | Name der Domain |
| 12 | `SUPERNODE_DEFAULT` | `SUPERNODEDEFAULT` | `5` | nicht mehr verwendet |
| 13 | `V4_PREFIX` | `V4PREFIX` | `10.25.0` | IPv4-Netz, ohne das letzte Oktett |
| 14 | `V6_PREFIX` | `V6PREFIX` | `fd66:666e:6566:6419` | IPv6-Netz (/64) |
| 15 | `WIFICH_24` | `WIFICH24` | `9` | Kanal 2.4 GHz |
| 16 | `WIFICH_5` | `WIFICH5` | `44` | Kanal 5 GHz |
| 17 | `MAP_LAT` | `MAPLAT` | `51.227356` | Kartenmitte im Config-Mode |
| 18 | `MAP_LON` | `MAPLON` | `6.948973` | ebenso |
| 19 | `MAP_ZOOM` | `MAPZOOM` | `8` | Zoomstufe dazu |
| 20 | `DOMAIN_HASH` | `DOMAINHASH` | 64 Hex-Zeichen | `domain_seed` in Gluon |
| 21 | `META_NAME` (\_) | `METANAME` | `Freifunk_im_Neanderland` | Name der Community in den Texten |
| 22 | `META_WEBSITE` | `METAWEBSITE` | `www.neanderfunk.de` | Website, ohne `https://` |
| 23 | `MAP_WEBSITE` | `MAPWEBSITE` | `karte.neanderfunk.de` | Karte, ohne `https://` |
| 24 | `FWWEBSITE_HOST` | `FWWEBSITEHOST` | `firmware` | Firmwareserver, Hostname |
| 25 | `FWWEBSITE_TLD` | `FWWEBSITETLD` | `ffnef.de` | Firmwareserver, Domain |
| 26 | `OPKG_FQDN` | `OPKGFQDN` | `firmware.ffnef.de` | Server der Paketfeeds |
| 27 | `SUPERNODE_TLD` | `SUPERNODETLD` | `ffnef.de` | Domain der Supernodes |
| 28 | `DOMAIN_REGION_DE` (\_) | `DOMAINREGIONDE` | `in_Absprache_mit_...` | Textbaustein, deutsch |
| 29 | `DOMAIN_REGION_EN` (\_) | `DOMAINREGIONEN` | `in_coordination_with_...` | Textbaustein, englisch |
| 30 | `SETUP_SKIP` | `SETUPSKIP` | `false` | `true`: Image ohne Config-Mode beim ersten Start |
| 33 | `DOMAIN_LONGNAME` (\_) | `DOMAINLONGNAME` | `Freifunk_Halteverbot_(Neanderfunk)` | `site_name` in Gluon |

Baut man nur ein Multidomain-Image, stehen diese Werte besser im Template, unter
`templates/<name>/domains/`. So macht es
[FirmwareConfigs](https://github.com/Neanderfunk/FirmwareConfigs): Dort wirken aus
der Sites-Datei nur die Felder 1 bis 4 und 30 bis 32, der Rest ist Füllung.
