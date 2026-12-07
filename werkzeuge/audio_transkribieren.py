#!/usr/bin/env python3
"""Transkribiert schnitt/ton16k.wav lokal auf Apple Silicon mit Wort-Zeitstempeln.

Backends (automatisch in dieser Reihenfolge):
  1. mlx-whisper     (sehr schnell auf Apple Silicon, Standard: mlx-community/whisper-large-v3-turbo)
  2. faster-whisper  (CPU/Int8 Fallback)
  3. whisper-cli     (whisper.cpp Fallback, falls installiert)

Erzeugt im Ordner <projekt>/schnitt/:
  transkript.json    Vollständige Segmente + Wort-Zeitstempel
  transkript.txt     Gut lesbares Transkript mit Zeitstempeln [mm:ss.ss] für Claude
  phrasen.json       Erkannte Sprechphrasen (Quellzeit [a, b]) auf Basis aktiver Sprachschwelle
  phrasen_text.json  Phrasen mit zugeordneten Wörtern (Basis für rohschnitt.py)
  phrasen.txt        Zeilenweise Übersicht aller Phrasen mit Pausenlänge (+x.xx s)
  ctc_woerter.json   Wort-Zeitstempel im einheitlichen Format (optional per --ctc mit wav2vec2 verfeinert)

Aufruf:
  python3 audio_transkribieren.py <projektordner> [--sprache de] [--modell ...] [--ctc]
"""
from __future__ import annotations
import argparse
import json
import os
import shutil
import subprocess
import sys
import numpy as np

HIER = os.path.dirname(os.path.abspath(__file__))
if HIER not in sys.path:
    sys.path.insert(0, HIER)
from pegel_hilfen import lade_pegel_5ms, globaler_sprachpegel, schwellen


def erkenne_phrasen(ton16_pfad: str, min_pause_s: float = 0.28, min_dauer_s: float = 0.08) -> list[list[float]]:
    """Segmentiert Sprechphrasen robust anhand der aktiven Sprachschwelle (funktioniert auch bei leisen Studiomikros)."""
    D = lade_pegel_5ms(ton16_pfad)
    g_sprache = globaler_sprachpegel(D)
    n = len(D)
    aktiv = np.zeros(n, dtype=bool)
    # Schwellen in 2-Sekunden-Blöcken auswerten (schnell & adaptiv)
    block = 400
    for i0 in range(0, n, block):
        i1 = min(n, i0 + block)
        _, _, thr_e, _, _ = schwellen(D, (i0 + i1) / 400.0, fenster_s=15.0, global_sprache=g_sprache)
        aktiv[i0:i1] = D[i0:i1] >= thr_e

    runs: list[list[int]] = []
    i = 0
    min_frames = max(2, int(round(min_dauer_s * 200)))
    while i < n:
        if aktiv[i]:
            j = i
            while j < n and aktiv[j]:
                j += 1
            if j - i >= min_frames:
                runs.append([i, j])
            i = j
        else:
            i += 1

    # Zusammenführen wenn Lücke < min_pause_s
    gap_frames = int(round(min_pause_s * 200))
    merged: list[list[int]] = []
    for a, b in runs:
        if merged and a - merged[-1][1] < gap_frames:
            merged[-1][1] = b
        else:
            merged.append([a, b])

    return [[round(a / 200.0, 3), round(b / 200.0, 3)] for a, b in merged]


def transkribiere_mlx(ton16: str, sprache: str, modell: str):
    import mlx_whisper  # type: ignore
    print(f'Transkribiere lokal mit mlx-whisper ({modell}) …')
    res = mlx_whisper.transcribe(
        ton16,
        path_or_hf_repo=modell,
        language=sprache,
        word_timestamps=True,
        condition_on_previous_text=False,
        verbose=False,
    )
    segmente = []
    woerter = []
    for seg in res.get('segments', []):
        s_a = round(float(seg.get('start', 0.0)), 3)
        s_b = round(float(seg.get('end', s_a)), 3)
        txt = str(seg.get('text', '')).strip()
        if txt:
            segmente.append({'a': s_a, 'b': s_b, 'text': txt})
        for w in seg.get('words', []) or []:
            wt = str(w.get('word', '')).strip()
            if not wt:
                continue
            wa = round(float(w.get('start', s_a)), 3)
            wb = round(max(wa + 0.02, float(w.get('end', wa + 0.08))), 3)
            woerter.append([wa, wb, wt])
    return segmente, woerter, 'mlx_whisper'


def transkribiere_faster_whisper(ton16: str, sprache: str, modell: str):
    from faster_whisper import WhisperModel  # type: ignore
    fw_mod = modell if '/' not in modell else 'large-v3-turbo'
    print(f'Transkribiere lokal mit faster-whisper ({fw_mod}) …')
    model = WhisperModel(fw_mod, device='cpu', compute_type='int8')
    segs_iter, _ = model.transcribe(ton16, language=sprache, word_timestamps=True, vad_filter=True)
    segmente = []
    woerter = []
    for seg in segs_iter:
        s_a, s_b = round(float(seg.start), 3), round(float(seg.end), 3)
        txt = seg.text.strip()
        if txt:
            segmente.append({'a': s_a, 'b': s_b, 'text': txt})
        for w in seg.words or []:
            wt = w.word.strip()
            if not wt:
                continue
            wa = round(float(w.start), 3)
            wb = round(max(wa + 0.02, float(w.end)), 3)
            woerter.append([wa, wb, wt])
    return segmente, woerter, 'faster_whisper'


def transkribiere_whisper_cli(ton16: str, sprache: str):
    cli = shutil.which('whisper-cli')
    modell = os.path.expanduser('~/.cache/whisper/ggml-large-v3-turbo.bin')
    if not cli or not os.path.exists(modell):
        raise RuntimeError('Kein Transkriptions-Backend gefunden (mlx-whisper, faster-whisper oder whisper-cli). Bitte ./setup.sh ausführen.')
    print('Transkribiere mit whisper-cli …')
    out_prefix = ton16 + '.wcli'
    subprocess.run([cli, '-m', modell, '-l', sprache, '-ml', '1', '-sow', '-oj', '-of', out_prefix, '-f', ton16], check=True, capture_output=True)
    data = json.load(open(out_prefix + '.json', encoding='utf-8'))
    woerter = []
    for seg in data.get('transcription', []):
        tx = seg.get('text', '').strip()
        if tx:
            wa = round(seg['offsets']['from'] / 1000.0, 3)
            wb = round(max(wa + 0.02, seg['offsets']['to'] / 1000.0), 3)
            woerter.append([wa, wb, tx])
    try:
        os.remove(out_prefix + '.json')
    except OSError:
        pass
    return [], woerter, 'whisper_cli'


def format_mmss(sec: float) -> str:
    m = int(max(0.0, sec) // 60)
    s = max(0.0, sec) - m * 60
    return f'{m:02d}:{s:05.2f}'


def main():
    ap = argparse.ArgumentParser(description='Lokale Transkription mit Wort-Zeitstempeln')
    ap.add_argument('projekt', help='Projektordner (enthält schnitt/ton16k.wav)')
    ap.add_argument('--sprache', default='de', help='Sprachcode (Standard: de)')
    ap.add_argument('--modell', default='mlx-community/whisper-large-v3-turbo', help='Whisper-Modell')
    ap.add_argument('--ctc', action='store_true', help='Optional: 20-ms CTC-Wort-Alignment mit wav2vec2 ausführen')
    args = ap.parse_args()

    projekt = os.path.abspath(args.projekt)
    schnitt_dir = os.path.join(projekt, 'schnitt')
    ton16 = os.path.join(schnitt_dir, 'ton16k.wav')
    if not os.path.exists(ton16):
        sys.exit(f'Fehlt: {ton16} (zuerst ton_mastern.py --quelle ausführen)')

    segmente, woerter, backend = [], [], ''
    fehler = []
    for fn in (
        lambda: transkribiere_mlx(ton16, args.sprache, args.modell),
        lambda: transkribiere_faster_whisper(ton16, args.sprache, args.modell),
        lambda: transkribiere_whisper_cli(ton16, args.sprache),
    ):
        try:
            segmente, woerter, backend = fn()
            break
        except Exception as exc:
            fehler.append(str(exc))
    else:
        sys.exit('Transkription fehlgeschlagen:\n  - ' + '\n  - '.join(fehler))

    # Falls ein Modell nur Segmente ohne Wortzeiten liefert, gleichmäßig interpolieren
    if not woerter and segmente:
        for seg in segmente:
            toks = seg['text'].split()
            if not toks:
                continue
            dt = max(0.05, seg['b'] - seg['a']) / len(toks)
            for idx, tok in enumerate(toks):
                wa = round(seg['a'] + idx * dt, 3)
                wb = round(seg['a'] + (idx + 1) * dt, 3)
                woerter.append([wa, wb, tok])

    # Sprechphrasen anhand aktiver Sprachschwelle erkennen
    phrasen = erkenne_phrasen(ton16)
    if not phrasen and woerter:
        phrasen = [[woerter[0][0], woerter[-1][1]]]

    # Wörter (überlappend!) den Phrasen zuordnen
    phrasen_text = []
    ctc_map = {}
    zeilen = []
    for k, (p0, p1) in enumerate(phrasen):
        ws = [
            w for w in woerter
            if (min(w[1], p1 + 0.08) - max(w[0], p0 - 0.08) >= 0.015) or (p0 - 0.06 <= 0.5 * (w[0] + w[1]) <= p1 + 0.06)
        ]
        phrasen_text.append({'i': k, 'a': p0, 'b': p1, 'w': ws})
        ctc_map[str(k)] = ws
        gap = p0 - phrasen[k - 1][1] if k > 0 else 0.0
        text = ' '.join(w[2] for w in ws).strip()
        zeilen.append(f'{k:04d} {p0:8.2f}-{p1:8.2f} (+{gap:4.2f}) | {text}')

    json.dump({'backend': backend, 'sprache': args.sprache, 'segmente': segmente, 'woerter': woerter},
              open(os.path.join(schnitt_dir, 'transkript.json'), 'w', encoding='utf-8'), ensure_ascii=False, indent=1)
    json.dump(phrasen, open(os.path.join(schnitt_dir, 'phrasen.json'), 'w', encoding='utf-8'))
    json.dump(phrasen_text, open(os.path.join(schnitt_dir, 'phrasen_text.json'), 'w', encoding='utf-8'), ensure_ascii=False, indent=1)
    json.dump(ctc_map, open(os.path.join(schnitt_dir, 'ctc_woerter.json'), 'w', encoding='utf-8'), ensure_ascii=False)
    open(os.path.join(schnitt_dir, 'phrasen.txt'), 'w', encoding='utf-8').write('\n'.join(zeilen) + '\n')

    # Lesbares Transkript für Claude
    tr_zeilen = []
    if segmente:
        for s in segmente:
            tr_zeilen.append(f"[{format_mmss(s['a'])}–{format_mmss(s['b'])}] {s['text']}")
    else:
        for p in phrasen_text:
            txt = ' '.join(w[2] for w in p['w']).strip()
            if txt:
                tr_zeilen.append(f"[{format_mmss(p['a'])}–{format_mmss(p['b'])}] {txt}")
    open(os.path.join(schnitt_dir, 'transkript.txt'), 'w', encoding='utf-8').write('\n'.join(tr_zeilen) + '\n')

    print(f'✓ Transkription ({backend}): {len(woerter)} Wörter · {len(phrasen)} Phrasen → schnitt/transkript.txt')

    if args.ctc:
        ctc_script = os.path.join(HIER, 'ctc_woerter.py')
        print('Starte optionales 20-ms CTC-Wort-Alignment …')
        r = subprocess.run([sys.executable, ctc_script, projekt])
        if r.returncode != 0:
            print('Hinweis: Optionales CTC-Alignment übersprungen (Whisper-Wortzeiten bleiben aktiv).')


if __name__ == '__main__':
    main()
