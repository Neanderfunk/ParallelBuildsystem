#!/usr/bin/env python3
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Geraeteliste eines Laufs als Markdown, zum Verlinken in den Release Notes.

  geraeteliste.py erfassen --gluon <dir> --target <t> --images <dir>
                           --version <v> [--lua <lua>] --aus <datei.json>
      Nach dem Bau eines Targets: welche Geraete der Target-Datei haben ein
      Image, wie heissen sie. Muss laufen, solange openwrt/tmp da ist.

  geraeteliste.py liste --manifest <datei> --version <v> [--kopf <datei>]
                        --aus <datei.md> <datei.json> ...
      Am Ende der Domain: alle Targets zu einer Liste zusammenfassen.

Quellen: Gluons Target-Dateien (Image-Name, OpenWrt-Profil, broken), OpenWrts
tmp/.targetinfo (lesbare Namen, auch die baugleicher Modelle), die fertigen
Images und das Manifest (wer dort fehlt, bekommt kein Auto-Update).
"""
import argparse
import collections
import json
import os
import re
import subprocess
import sys

HIER = os.path.dirname(os.path.abspath(__file__))

# Hersteller aus mehreren Woertern; sonst gilt das erste Wort des Namens.
MEHRTEILIG = ['Extreme Networks', 'Hewlett-Packard', 'Mojo Networks', 'AirTight Networks',
              'Plasma Cloud', 'Raspberry Pi', 'Western Digital']

# OpenWrt nennt diese Images nur "Generic x86/64" usw.
PC = 'PC und virtuelle Maschinen'
PC_NAMEN = {
    'x86-64': '64 Bit',
    'x86-generic': '32 Bit',
    'x86-legacy': '32 Bit, sehr alte PCs',
    'x86-geode': 'AMD Geode',
}


def namen_je_profil(targetinfo, target):
    """OpenWrt-Profil -> Liste der Namen; der eigentliche Name steht zuletzt."""
    board = target.replace('-', '/', 1)
    namen, aktuell, profil = collections.defaultdict(list), None, None
    with open(targetinfo, encoding='utf-8') as f:
        for zeile in f:
            schluessel, _, wert = zeile.rstrip('\n').partition(': ')
            if schluessel == 'Target':
                aktuell, profil = wert, None
            elif schluessel == 'Target-Profile':
                profil = re.sub(r'^DEVICE_', '', wert)
            elif schluessel == 'Target-Profile-Name' and profil and aktuell == board:
                namen[profil].append(' '.join(wert.split()))
                profil = None
    return namen


def erfassen(a):
    aus = subprocess.run([a.lua, os.path.join(HIER, 'geraete-aus-targets.lua'), a.gluon, a.target],
                         check=True, capture_output=True, text=True).stdout
    namen = namen_je_profil(os.path.join(a.gluon, 'openwrt/tmp/.targetinfo'), a.target)
    dateien = []
    for d in ('sysupgrade', 'factory', 'other'):
        p = os.path.join(a.images, d)
        if os.path.isdir(p):
            dateien += os.listdir(p)
    geraete = []
    for zeile in aus.splitlines():
        image, profil, broken = zeile.split('\t')
        stamm = '-%s-%s' % (a.version, image)
        # exakt: "...-ex6150-sysupgrade.bin" oder "...-ex6150.img", nicht "...-ex6150v2..."
        if not any(re.search(re.escape(stamm) + r'(-sysupgrade)?\.[a-z.]+$', n) for n in dateien):
            continue
        geraete.append({'image': image, 'target': a.target, 'broken': broken == 'broken',
                        'namen': namen.get(profil) or [image]})
    with open(a.aus, 'w', encoding='utf-8') as f:
        json.dump(geraete, f, ensure_ascii=False, indent=1)
    print('  Geraeteliste %s: %d Geraete' % (a.target, len(geraete)))


def hersteller_und_modell(name):
    for h in MEHRTEILIG:
        if name.lower().startswith(h.lower() + ' '):
            return h, name[len(h) + 1:]
    h, _, modell = name.partition(' ')
    return (h, modell) if modell else ('Sonstige', name)


def zeilen_je_geraet(g):
    """(Hersteller, Modell, baugleich mit) - das Geraet selbst und baugleiche."""
    if g['target'] in PC_NAMEN:
        return [(PC, PC_NAMEN[g['target']], '')]
    haupt = g['namen'][-1]
    r = [hersteller_und_modell(haupt) + ('',)]
    for n in g['namen'][:-1]:
        zusatz = ' (%s)' % haupt
        r.append(hersteller_und_modell(n[:-len(zusatz)] if n.endswith(zusatz) else n) + (haupt,))
    return r


def zelle(s):
    return s.replace('|', '/')


def liste(a):
    geraete = {}
    for p in a.teile:
        with open(p, encoding='utf-8') as f:
            for g in json.load(f):
                geraete[(g['target'], g['image'])] = g
    with open(a.manifest, encoding='utf-8') as f:
        manifest = {z.split()[0] for z in f if len(z.split()) == 5}

    # OpenWrt schreibt manche Hersteller verschieden (NETGEAR, Netgear): die
    # haeufigste Schreibweise gilt.
    schreibweisen = collections.defaultdict(collections.Counter)
    zeilen = []
    for g in geraete.values():
        for h, m, gleich in zeilen_je_geraet(g):
            schreibweisen[h.lower()][h] += 1
            zeilen.append((h.lower(), m, gleich, g))
    name = {k: sorted(c.items(), key=lambda x: (-x[1], x[0]))[0][0] for k, c in schreibweisen.items()}

    gruppen = collections.defaultdict(list)
    for h, m, gleich, g in zeilen:
        hinweis = []
        if gleich:
            hinweis.append('baugleich mit ' + gleich)
        if g['image'] not in manifest:
            hinweis.append('kein Auto-Update')
        if g['broken']:
            hinweis.append('eingeschränkt')
        gruppen[name[h]].append((m, g['target'], ', '.join(hinweis)))

    aus = ['# Geräteliste ' + a.version, '']
    if a.kopf and os.path.isfile(a.kopf):
        with open(a.kopf, encoding='utf-8') as f:
            aus += [f.read().rstrip('\n').replace('{VERSION}', a.version), '']
    aus += ['%d Modelle, %d Images. Automatisch aus dem Build erzeugt.' % (len(zeilen), len(geraete)), '']
    for h in sorted(gruppen, key=lambda x: (x == PC, x.lower())):
        aus += ['## ' + h, '', '| Modell | Hinweis | Target |', '|---|---|---|']
        aus += ['| %s | %s | %s |' % (zelle(m), zelle(hin), t)
                for m, t, hin in sorted(set(gruppen[h]), key=lambda x: (x[0].lower(), x[1]))]
        aus.append('')
    je_target = collections.Counter(g['target'] for g in geraete.values())
    aus += ['## Targets', '', '| Target | Images |', '|---|---:|']
    aus += ['| %s | %d |' % x for x in sorted(je_target.items())]
    with open(a.aus, 'w', encoding='utf-8') as f:
        f.write('\n'.join(aus) + '\n')
    print('Geraeteliste: %d Modelle, %d Images, %d Targets -> %s'
          % (len(zeilen), len(geraete), len(je_target), os.path.basename(a.aus)))


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    s = p.add_subparsers(dest='was', required=True)
    e = s.add_parser('erfassen')
    for o in ('--gluon', '--target', '--images', '--version', '--aus'):
        e.add_argument(o, required=True)
    e.add_argument('--lua', default='lua5.1')
    e.set_defaults(tun=erfassen)
    l = s.add_parser('liste')
    for o in ('--manifest', '--version', '--aus'):
        l.add_argument(o, required=True)
    l.add_argument('--kopf')
    l.add_argument('teile', nargs='+')
    l.set_defaults(tun=liste)
    a = p.parse_args()
    a.tun(a)


if __name__ == '__main__':
    sys.exit(main())
