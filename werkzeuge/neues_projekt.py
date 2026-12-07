#!/usr/bin/env python3
"""Ein-Befehl-Start für ein neues Videoprojekt!

Erzeugt aus einem beliebigen Rohvideo in einem Rutsch:
  1. Projektordner `projekte/<name>/` (roh/, schnitt/, studio/ton/, broll/, fertig/)
  2. Audio-Extraktion (48 kHz + 16 kHz) & −14 LUFS Studio-Mastering der Live-Stimmquelle
  3. Lokale Transkription mit Wort-Zeitstempeln (Apple Silicon mlx-whisper / faster-whisper)
  4. Automatischer Rohschnitt (Stille + Rauschen + Doppel-Takes raus)
  5. 5-ms-Feinschnitt (Wortkanten, innere Pausen/Atem, abgeschnittene Endlaute retten)
  6. Fertige `studio/timeline.json` + Millisekunden-Prüfbericht für den Live-Player!

Aufruf:
  python3 werkzeuge/neues_projekt.py <projektname> <video.mp4> [--sprache de] [--tempo 1.0] [--ohne-vorschau] [--ctc] [--kopieren]
"""
from __future__ import annotations
import argparse
import os
import re
import shutil
import subprocess
import sys

HIER = os.path.dirname(os.path.abspath(__file__))
PAKET = os.path.dirname(HIER)


def slugify(name: str) -> str:
    s = name.strip().lower()
    for a, b in (('ä', 'ae'), ('ö', 'oe'), ('ü', 'ue'), ('ß', 'ss'), (' ', '-')):
        s = s.replace(a, b)
    s = re.sub(r'[^a-z0-9._-]+', '-', s)
    return s.strip('-') or 'mein-video'


def main():
    ap = argparse.ArgumentParser(description='Neues Videoprojekt in einem Schritt anlegen & vorschneiden')
    ap.add_argument('name', help='Projektname (z. B. mein-erstes-video)')
    ap.add_argument('video', help='Pfad zum Rohvideo (z. B. eingang/aufnahme.mp4)')
    ap.add_argument('--sprache', default='de', help='Sprache für Transkription (Standard: de)')
    ap.add_argument('--modell', default='mlx-community/whisper-large-v3-turbo', help='Whisper-Modell')
    ap.add_argument('--tempo', type=float, default=1.0, help='Abspieltempo (Standard: 1.0)')
    ap.add_argument('--ohne-vorschau', action='store_true', help='Keine kamera_vorschau.mp4 erzeugen')
    ap.add_argument('--ohne-feinschnitt', action='store_true', help='Nur Rohschnitt ohne 5-ms-Pausen-/Endlaut-Pass')
    ap.add_argument('--ctc', action='store_true', help='Optional: 20-ms CTC-Wort-Alignment mit wav2vec2')
    ap.add_argument('--kopieren', action='store_true', help='Rohvideo kopieren statt verlinken (verbraucht mehr Speicher)')
    args = ap.parse_args()

    video_abs = os.path.abspath(args.video)
    if not os.path.exists(video_abs):
        sys.exit(f'Video nicht gefunden: {video_abs}')

    slug = slugify(args.name)
    proj = os.path.join(PAKET, 'projekte', slug)
    for sub in ('roh', 'schnitt', 'studio/ton', 'broll', 'fertig'):
        os.makedirs(os.path.join(proj, sub), exist_ok=True)

    # Rohvideo in roh/ ablegen (Standard: Symlink spart Speicher & Zeit, --kopieren kopiert die Datei)
    ziel_video = os.path.join(proj, 'roh', os.path.basename(video_abs))
    if os.path.abspath(ziel_video) != video_abs:
        if os.path.lexists(ziel_video):
            os.remove(ziel_video)
        if args.kopieren:
            print(f'Kopiere Rohvideo → {ziel_video} …')
            shutil.copy2(video_abs, ziel_video)
        else:
            os.symlink(video_abs, ziel_video)

    py = sys.executable

    def schritt(titel: str, cmd: list[str]):
        print(f'\n=== {titel} ===')
        subprocess.run(cmd, check=True)

    schritt('1/6 Ton extrahieren & auf −14 LUFS mastern', [
        py, os.path.join(HIER, 'ton_mastern.py'), '--quelle', ziel_video, '--projekt', proj,
    ])

    tr_cmd = [py, os.path.join(HIER, 'audio_transkribieren.py'), proj, '--sprache', args.sprache, '--modell', args.modell]
    if args.ctc:
        tr_cmd.append('--ctc')
    schritt('2/6 Transkribieren (Wort-Zeitstempel)', tr_cmd)

    roh_cmd = [py, os.path.join(HIER, 'rohschnitt.py'), proj, '--tempo', str(args.tempo)]
    if args.ohne_vorschau:
        roh_cmd.append('--ohne-vorschau')
    schritt('3/6 Automatischer Rohschnitt + Basis-Timeline', roh_cmd)

    if not args.ohne_feinschnitt:
        schritt('4/6 5-ms-Wortkanten & innere Pausen straffen', [
            py, os.path.join(HIER, 'kanten_alle.py'), proj,
        ])
        subprocess.run([py, os.path.join(HIER, 'pausen_in_stuecken.py'), proj], check=True)
        subprocess.run([py, os.path.join(HIER, 'timeline_korrigieren.py'), proj], check=True)

        schritt('5/6 Abgeschnittene Endlaute (t/k/p/s) retten', [
            py, os.path.join(HIER, 'endlaute_finden.py'), proj, '--schreiben',
        ])
        subprocess.run([py, os.path.join(HIER, 'timeline_korrigieren.py'), proj], check=True)
    else:
        print('\n=== 4–5/6 Feinschnitt übersprungen (--ohne-feinschnitt) ===')

    schritt('6/6 Millisekunden-Prüfung', [
        py, os.path.join(HIER, 'ms_pruefer.py'), proj,
    ])

    tl_pfad = os.path.join(proj, 'studio', 'timeline.json')
    print('\n======================================================')
    print(f'✓ PROJEKT FERTIG: {proj}')
    print(f'  Live-Timeline:  {tl_pfad}')
    print(f'  Transkript:     {os.path.join(proj, "schnitt", "transkript.txt")}')
    print('  → Öffne jetzt „Claude Video Studio.app“ und wähle den Projektordner!')
    print('======================================================')


if __name__ == '__main__':
    main()
