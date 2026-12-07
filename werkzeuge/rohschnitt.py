#!/usr/bin/env python3
"""Automatischer Rohschnitt-Generator + Basis-Timeline-Builder.

Eingang im Projektordner:
  roh/<video>                 Original-Aufnahme
  schnitt/ton16k.wav          16-kHz-Mono-Ton
  schnitt/phrasen_text.json   Erkannte Sprechphrasen + Wörter
  schnitt/ctc_woerter.json    Wort-Zeitstempel (Whisper oder 20-ms CTC)

Was dieses Skript tut:
  1. Entfernt lange Stille, reines Raumrauschen/Atem und offensichtliche Halluzinationen.
  2. Erkennt einfache Versprecher / Doppel-Takes (z. B. wenn der Sprecher einen Satz abbricht
     und direkt danach mit denselben 2–4 Anfangswörtern neu ansetzt) und protokolliert jeden
     rausgenommenen Take in `schnitt/schnitt_liste.json` (kann jederzeit geändert werden).
  3. Setzt die Ränder mit aktiver Sprachschwelle (funktioniert auch bei leisen Studiomikros)
     und Überlappungs-Wortfilter (kein abgeschnittenes Randwort).
  4. Erzeugt:
       schnitt/schnitt_liste.json
       schnitt/schnitt.json
       studio/timeline_basis.json
       studio/korrekturen.json  (nur falls noch nicht vorhanden)
       studio/kamera_vorschau.mp4 (optional, schnell springende Arbeitskopie für den Player)
  5. Ruft `timeline_korrigieren.py` auf → fertige `studio/timeline.json` für den Live-Player!

Aufruf:
  python3 rohschnitt.py <projektordner> [--aus-liste] [--ohne-vorschau] [--tempo 1.0] [--behalte-doppelte]
"""
from __future__ import annotations
import argparse
import glob
import json
import os
import re
import subprocess
import sys
import unicodedata
import numpy as np

HIER = os.path.dirname(os.path.abspath(__file__))
if HIER not in sys.path:
    sys.path.insert(0, HIER)
from pegel_hilfen import lade_pegel_5ms, globaler_sprachpegel, schwellen, woerter_laden, woerter_ueberlappend

# Typische Whisper-Halluzinationen auf kurzen Geräuschen / Stille
HALLUZINATIONEN = {
    'vielen dank', 'vielen dank.', 'danke', 'danke.', 'danke fürs zuschauen',
    'danke fürs zuschauen.', 'untertitelung des zdf', 'untertitel der amara.org-community',
    'bis zum nächsten mal', 'bis zum nächsten mal.', 'musik', '[musik]', '(musik)',
    'applaus', '[applaus]', 'tchüss', 'tschüss', 'subtitles by', 'thank you', 'thank you.',
}


def norm_wort(w: str) -> str:
    w = unicodedata.normalize('NFC', str(w).lower())
    for a, b in (('ä', 'ae'), ('ö', 'oe'), ('ü', 'ue'), ('ß', 'ss')):
        w = w.replace(a, b)
    return re.sub(r'[^a-z0-9]+', '', w)


def ffprobe_video(pfad: str) -> dict:
    cmd = [
        'ffprobe', '-v', 'error', '-select_streams', 'v:0',
        '-show_entries', 'stream=width,height,r_frame_rate,duration:format=duration',
        '-of', 'json', pfad,
    ]
    r = subprocess.run(cmd, capture_output=True, text=True)
    if r.returncode != 0 or not r.stdout.strip():
        return {'fps': 30, 'dauer': 0.0, 'width': 1920, 'height': 1080}
    j = json.loads(r.stdout)
    st = (j.get('streams') or [{}])[0]
    fmt = j.get('format') or {}
    rfr = st.get('r_frame_rate', '30/1')
    try:
        a, b = rfr.split('/')
        fps = max(1, int(round(float(a) / max(1.0, float(b)))))
    except Exception:
        fps = 30
    dur = float(st.get('duration') or fmt.get('duration') or 0.0)
    return {
        'fps': fps,
        'dauer': round(dur, 4),
        'width': int(st.get('width') or 1920),
        'height': int(st.get('height') or 1080),
    }


def finde_rohvideo(projekt: str) -> str:
    roh_dir = os.path.join(projekt, 'roh')
    kandidaten = []
    for ext in ('*.mp4', '*.mov', '*.m4v', '*.mkv'):
        kandidaten.extend(glob.glob(os.path.join(roh_dir, ext)))
        kandidaten.extend(glob.glob(os.path.join(roh_dir, ext.upper())))
    kandidaten = sorted(set(kandidaten))
    if not kandidaten:
        sys.exit(f'Kein Rohvideo in {roh_dir} gefunden.')
    return kandidaten[0]


def erkenne_verwerfbare_phrasen(P: list, D: np.ndarray, g_sprache: float, behalte_doppelte: bool) -> tuple[list[int], dict[str, str]]:
    """Filtert Rauschen, Halluzinationen und offensichtliche Satz-Abbrecher / Doppel-Takes."""
    gruende: dict[str, str] = {}
    texte = []
    norm_tokens = []

    for p in P:
        txt = ' '.join(w[2] for w in p.get('w', [])).strip()
        texte.append(txt)
        toks = [norm_wort(w[2]) for w in p.get('w', []) if norm_wort(w[2])]
        norm_tokens.append(toks)

    behalten = []
    for idx, p in enumerate(P):
        a, b = float(p['a']), float(p['b'])
        dauer = b - a
        i0, i1 = max(0, int(a * 200)), min(len(D), max(int(a * 200) + 1, int(b * 200)))
        _, _, thr_e, _, _ = schwellen(D, 0.5 * (a + b), global_sprache=g_sprache)
        peak = float(D[i0:i1].max()) if i1 > i0 else -90.0

        txt = texte[idx]
        toks = norm_tokens[idx]

        # 1. Reines Rauschen ohne Sprache
        if peak < thr_e - 2.0 or dauer < 0.08:
            gruende[str(idx)] = 'nur Raumrauschen / zu kurz'
            continue
        # 2. Whisper-Halluzination auf Geräusch
        if txt.lower().strip() in HALLUZINATIONEN and dauer < 2.2:
            gruende[str(idx)] = f'Whisper-Halluzination („{txt}“)'
            continue
        # 3. Leeres Transkript sehr kurz (z. B. Huster / Klicken)
        if not toks and dauer < 0.8:
            gruende[str(idx)] = 'Geräusch ohne Wörter'
            continue

        # 4. Offensichtlicher abgebrochener Take / Satz-Neustart (direkt danach wiederholt)
        if not behalte_doppelte and toks and idx + 1 < len(P):
            # Nächste nicht-leere Phrase suchen
            nxt_idx = idx + 1
            while nxt_idx < len(P) and not norm_tokens[nxt_idx]:
                nxt_idx += 1
            if nxt_idx < len(P):
                nxt = norm_tokens[nxt_idx]
                abstand = float(P[nxt_idx]['a']) - b
                # Gleiche ersten 2–4 Wörter kurz hintereinander und diese Phrase ist kürzer oder bricht ab
                k_match = min(len(toks), len(nxt), 4)
                if abstand <= 4.5 and k_match >= 2 and toks[:k_match] == nxt[:k_match] and len(toks) <= len(nxt) + 1:
                    if len(toks) <= 8:
                        gruende[str(idx)] = f'Doppel-Take / Neuansatz (wiederholt in Phrase {nxt_idx})'
                        continue

        behalten.append(idx)

    return behalten, gruende


def straffe_phrase(a: float, b: float, D: np.ndarray, g_sprache: float, max_pause: float = 0.24, rand: float = 0.035) -> list[list[float]]:
    """Trimmt stille Ränder und zerlegt lange Pausen innerhalb einer Phrase anhand aktiver Sprachschwelle."""
    n = len(D)
    i0 = max(0, min(n - 1, int(round(a * 200))))
    i1 = max(i0 + 1, min(n, int(round(b * 200))))
    seg = D[i0:i1]
    if len(seg) < 8:
        return [[a, b]]

    _, _, thr_e, _, _ = schwellen(D, 0.5 * (a + b), global_sprache=g_sprache)
    laut = seg >= thr_e
    if not laut.any():
        return []

    on = np.where(laut)[0]
    pa = max(a, (i0 + int(on[0])) / 200.0 - rand)
    pb = min(b, (i0 + int(on[-1]) + 1) / 200.0 + rand)

    teile = [[pa, pb]]
    # Innere Pausen >= max_pause herausschneiden (mit Sicherheitsrand)
    j = int(on[0])
    ende = int(on[-1])
    min_gap_frames = int(round(max_pause * 200))
    while j <= ende:
        if not laut[j]:
            k = j
            while k <= ende and not laut[k]:
                k += 1
            if k - j >= min_gap_frames:
                cut0 = (i0 + j) / 200.0 + rand
                cut1 = (i0 + k) / 200.0 - rand
                if teile[-1][0] + 0.04 < cut0 < cut1 < teile[-1][1] - 0.04:
                    letzt = teile.pop()
                    teile.append([letzt[0], cut0])
                    teile.append([cut1, letzt[1]])
            j = k
        else:
            j += 1

    return [[round(x, 3), round(y, 3)] for x, y in teile if y - x >= 0.04]


def baue_vorschau_proxy(roh_pfad: str, ziel_pfad: str, info: dict) -> str | None:
    """Erzeugt eine schnelle 1080p-Arbeitskopie mit dichtem Keyframe-Abstand (alle 15 Frames) für butterweiches Scrubbing."""
    if os.path.exists(ziel_pfad) and os.path.getmtime(ziel_pfad) >= os.path.getmtime(roh_pfad):
        return ziel_pfad
    print('Erzeuge schnelle Vorschau-Arbeitskopie (VideoToolbox 1080p, Keyframe alle 0,5 s) …')
    os.makedirs(os.path.dirname(ziel_pfad), exist_ok=True)
    tmp = ziel_pfad + '.tmp.mp4'
    cmd = [
        'ffmpeg', '-loglevel', 'error', '-y', '-i', roh_pfad,
        '-vf', 'scale=1920:1080:force_original_aspect_ratio=decrease,pad=1920:1080:(ow-iw)/2:(oh-ih)/2',
        '-c:v', 'h264_videotoolbox', '-b:v', '8M', '-g', '15', '-bf', '0',
        '-pix_fmt', 'yuv420p', '-an', '-movflags', '+faststart', tmp,
    ]
    r = subprocess.run(cmd, capture_output=True, text=True)
    if r.returncode != 0:
        # Software-Fallback
        cmd_sw = [
            'ffmpeg', '-loglevel', 'error', '-y', '-i', roh_pfad,
            '-vf', 'scale=1920:1080:force_original_aspect_ratio=decrease,pad=1920:1080:(ow-iw)/2:(oh-ih)/2',
            '-c:v', 'libx264', '-preset', 'veryfast', '-crf', '22', '-g', '15', '-bf', '0',
            '-pix_fmt', 'yuv420p', '-an', '-movflags', '+faststart', tmp,
        ]
        r2 = subprocess.run(cmd_sw, capture_output=True, text=True)
        if r2.returncode != 0:
            print('Hinweis: Vorschau-Proxy konnte nicht erstellt werden – Player nutzt das Original direkt.')
            return None
    os.replace(tmp, ziel_pfad)
    return ziel_pfad


def main():
    ap = argparse.ArgumentParser(description='Automatischer Rohschnitt + Basis-Timeline')
    ap.add_argument('projekt', help='Projektordner')
    ap.add_argument('--aus-liste', action='store_true', help='Vorhandene schnitt/schnitt_liste.json verwenden statt neu zu erkennen')
    ap.add_argument('--ohne-vorschau', action='store_true', help='Keine kamera_vorschau.mp4 erzeugen')
    ap.add_argument('--tempo', type=float, default=1.0, help='Abspieltempo (Standard: 1.0)')
    ap.add_argument('--max-pause', type=float, default=0.24, help='Maximale innere Pause in Sekunden (Standard: 0.24)')
    ap.add_argument('--behalte-doppelte', action='store_true', help='Doppel-Takes nicht automatisch entfernen')
    args = ap.parse_args()

    projekt = os.path.abspath(args.projekt)
    schnitt_dir = os.path.join(projekt, 'schnitt')
    studio_dir = os.path.join(projekt, 'studio')
    os.makedirs(studio_dir, exist_ok=True)

    roh_pfad = finde_rohvideo(projekt)
    roh_rel = os.path.relpath(roh_pfad, projekt)
    info = ffprobe_video(roh_pfad)

    ton16 = os.path.join(schnitt_dir, 'ton16k.wav')
    ph_pfad = os.path.join(schnitt_dir, 'phrasen_text.json')
    if not os.path.exists(ton16) or not os.path.exists(ph_pfad):
        sys.exit('Fehlt: schnitt/ton16k.wav oder schnitt/phrasen_text.json (zuerst audio_transkribieren.py ausführen)')

    D = lade_pegel_5ms(ton16)
    g_sprache = globaler_sprachpegel(D)
    P = json.load(open(ph_pfad, encoding='utf-8'))
    W = woerter_laden(projekt)
    WS = [w[0] for w in W]

    liste_pfad = os.path.join(schnitt_dir, 'schnitt_liste.json')
    if args.aus_liste and os.path.exists(liste_pfad):
        L = json.load(open(liste_pfad, encoding='utf-8'))
    else:
        behalten, gruende = erkenne_verwerfbare_phrasen(P, D, g_sprache, args.behalte_doppelte)
        L = {
            'tempo': args.tempo,
            'teile': [['haupt', behalten]],
            'gruende': gruende,
        }
        json.dump(L, open(liste_pfad, 'w', encoding='utf-8'), ensure_ascii=False, indent=2)

    tempo = float(L.get('tempo') or args.tempo or 1.0)
    stuecke = []
    t_dst = 0.0
    for teil_name, ids in L.get('teile', []):
        for item in ids:
            if isinstance(item, list):
                idx = int(item[0])
                a = float(item[1]) if item[1] is not None else float(P[idx]['a'])
                b = float(item[2]) if item[2] is not None else float(P[idx]['b'])
                exakt = len(item) > 3 and item[3] == 'exakt'
            else:
                idx = int(item)
                a, b = float(P[idx]['a']), float(P[idx]['b'])
                exakt = False

            bereiche = [[round(a, 3), round(b, 3)]] if exakt else straffe_phrase(a, b, D, g_sprache, max_pause=args.max_pause)
            for pa, pb in bereiche:
                if stuecke and pa < stuecke[-1]['src_b'] and pb > stuecke[-1]['src_a'] - 0.5:
                    pa = max(pa, stuecke[-1]['src_b'])
                if pb - pa < 0.04:
                    continue
                ws = woerter_ueberlappend(W, WS, pa, pb)
                txt = ' '.join(w[2] for w in ws).strip() or ' '.join(w[2] for w in P[idx].get('w', [])).strip()
                stuecke.append({
                    'teil': teil_name,
                    'id': len(stuecke),
                    'phrase_id': idx,
                    'src_a': round(pa, 3),
                    'src_b': round(pb, 3),
                    'dst_a': round(t_dst, 4),
                    'text': txt,
                })
                t_dst += (pb - pa) / tempo

    if not stuecke:
        sys.exit('Keine sprechenden Schnittstücke gefunden!')

    dauer = round(t_dst, 4)
    json.dump({'stuecke': stuecke, 'dauer': dauer, 'tempo': tempo},
              open(os.path.join(schnitt_dir, 'schnitt.json'), 'w', encoding='utf-8'), ensure_ascii=False, indent=1)

    # Schnittstücke + Sätze + Wörter für timeline_basis.json aufbauen
    tl_stuecke = []
    saetze = []
    woerter_proj = []
    for i, s in enumerate(stuecke):
        da = round(float(s['dst_a']), 4)
        db = round(da + (s['src_b'] - s['src_a']) / tempo, 4)
        tl_stuecke.append({
            'id': i,
            'dst_a': da,
            'dst_b': db,
            'src_a': s['src_a'],
            'src_b': s['src_b'],
            'ton_a': s['src_a'],
            'ton_b': s['src_b'],
            'text': s['text'],
        })
        if s['text']:
            saetze.append({
                'nr': len(saetze) + 1,
                't0': da,
                't1': db,
                'modus': 'GROSS',
                'kapitel': s.get('teil', 'Hauptteil').capitalize(),
                'text': s['text'],
            })
        for wa, wb, wt in woerter_ueberlappend(W, WS, s['src_a'], s['src_b']):
            ta = da + max(0.0, wa - s['src_a']) / tempo
            tb = da + min(s['src_b'] - s['src_a'], max(0.02, wb - s['src_a'])) / tempo
            woerter_proj.append([round(ta, 3), round(max(ta + 0.02, tb), 3), wt])

    woerter_proj.sort(key=lambda x: x[0])

    vorschau_rel = None
    if not args.ohne_vorschau:
        v_abs = baue_vorschau_proxy(roh_pfad, os.path.join(studio_dir, 'kamera_vorschau.mp4'), info)
        if v_abs:
            vorschau_rel = os.path.relpath(v_abs, projekt)

    stimme_rel = 'studio/ton/stimme_quelle.wav' if os.path.exists(os.path.join(projekt, 'studio', 'ton', 'stimme_quelle.wav')) else None
    audio_rel = 'schnitt/ton_schnitt.wav' if os.path.exists(os.path.join(projekt, 'schnitt', 'ton_schnitt.wav')) else stimme_rel

    # Ausgabemaße: immer sauber 1920x1080 (oder 16:9 Original wenn kleiner)
    out_w = 1920
    out_h = 1080

    basis = {
        'version': 1,
        'projekt': os.path.basename(projekt),
        'projekt_pfad': '.',
        'titel': os.path.basename(projekt),
        'fps': info['fps'] if info['fps'] in (24, 25, 30, 50, 60) else 30,
        'breite': out_w,
        'hoehe': out_h,
        'dauer': dauer,
        'tempo': tempo,
        'woerter_quelle': 'woerter_ueberlappend',
        'kamera_datei': roh_rel,
        'kamera_vorschau': vorschau_rel,
        'audio_datei': audio_rel,
        'stimme_datei': stimme_rel,
        'bett_datei': None,
        'lippensync_offset_s': 0.0,
        'kamera_box': {
            'ziel': {'x': 1476, 'y': 740, 'w': 400, 'h': 300},
            'radius': 24,
            'quelle_ausschnitt': {'x': 960, 'y': 120, 'w': 1920, 'h': 1440},
            'gespiegelt': False,
        },
        'buehne': {
            'hg_bild': None,
            'fenster_rect': {'x': 86, 'y': 48, 'w': 1748, 'h': 984},
            'fenster_radius': 18,
            'k_szene_ganz': False,
            'gleiten_s': 0.22,
        },
        'schnitt_stuecke': tl_stuecke,
        'segmente': [
            {
                'id': 'seg_000',
                't0': 0.0,
                't1': dauer,
                'zustand': 'voll',
                'datei': None,
                'art': 'kamera',
                'src_t0': 0.0,
                'src_rate': 1.0,
                'clip_dauer': 0.0,
                'zeit_punkte': [],
                'satz_nr': 1,
                'kapitel': 'Start',
                'hinweis': 'Kamera (Vollbild)',
                'locked': False,
            }
        ],
        'saetze': saetze,
        'kapitel': [{'titel': 'Start', 't0': 0.0}],
        'woerter': woerter_proj,
    }

    basis_pfad = os.path.join(studio_dir, 'timeline_basis.json')
    json.dump(basis, open(basis_pfad, 'w', encoding='utf-8'), ensure_ascii=False, indent=1)

    korr_pfad = os.path.join(studio_dir, 'korrekturen.json')
    if not os.path.exists(korr_pfad):
        json.dump({'korrekturen': []}, open(korr_pfad, 'w', encoding='utf-8'), ensure_ascii=False, indent=1)

    entfernt = len(L.get('gruende', {}))
    print(f'✓ Rohschnitt: {len(stuecke)} Stücke · Dauer {dauer:.1f} s ({int(dauer // 60)}:{int(dauer % 60):02d}) · {entfernt} Phrasen automatisch rausgefiltert')
    subprocess.run([sys.executable, os.path.join(HIER, 'timeline_korrigieren.py'), projekt], check=True)


if __name__ == '__main__':
    main()
