#!/usr/bin/env python3
"""Findet Schnittkanten, hinter denen ein leiser Endlaut (t, d, k, g, p, b, s, z, x, h: Verschluss-Stille,
dann kurzer Zisch-Knall) abgeschnitten wurde.

Je Teilende e (Quellzeit): sucht nach einem kurzen Hochton-Stoß (>3,5 kHz, ≥15 dB über örtlichem Hochton-Boden)
innerhalb von 150 ms nach dem letzten stimmhaften Vokal. Gefunden → Kante auf Stoß-Ende + 0,03 s verlängern.
Schreibt Korrekturen art "endlaut" {stueck, bei, nach} (quelle "auto_endlaut") in studio/korrekturen.json.

Aufruf:
  python3 endlaute_finden.py <projektordner> [timeline.json] [--schreiben]
"""
from __future__ import annotations
import bisect
import json
import os
import subprocess
import sys
import numpy as np

HIER = os.path.dirname(os.path.abspath(__file__))
if HIER not in sys.path:
    sys.path.insert(0, HIER)
from pegel_hilfen import woerter_laden


def main():
    if len(sys.argv) < 2:
        sys.exit('Aufruf: python3 endlaute_finden.py <projektordner> [timeline.json] [--schreiben]')

    P = os.path.abspath(sys.argv[1])
    TL = next((a for a in sys.argv[2:] if a.endswith('.json')), os.path.join(P, 'studio', 'timeline.json'))
    T = json.load(open(TL, encoding='utf-8'))

    W = woerter_laden(P)
    WS = [w[0] for w in W]

    wav_kandidaten = [
        os.path.join(P, 'studio', 'ton', 'stimme_quelle.wav'),
        os.path.join(P, 'schnitt', 'ton48k.wav'),
    ]
    wav_pfad = next((w for w in wav_kandidaten if os.path.exists(w)), None)
    if not wav_pfad:
        sys.exit('Keine 48-kHz-Stimmquelle gefunden (studio/ton/stimme_quelle.wav oder schnitt/ton48k.wav).')

    r = subprocess.run(
        ['ffmpeg', '-v', 'error', '-i', wav_pfad, '-ac', '1', '-ar', '48000', '-f', 'f32le', '-'],
        capture_output=True, check=True,
    ).stdout
    x = np.frombuffer(r, np.float32)
    N = 480
    m = len(x) // N  # 10-ms-Fenster
    if m < 20:
        print('Funde: 0')
        return

    fr = np.fft.rfftfreq(N, 1.0 / 48000.0)
    hm = fr > 3500
    lm = (fr > 80) & (fr < 1500)
    win = np.hanning(N)
    HF = np.empty(m, np.float32)
    LF = np.empty(m, np.float32)
    for a in range(0, m, 20000):
        b = min(m, a + 20000)
        F = np.abs(np.fft.rfft(x[a * N:b * N].reshape(-1, N) * win, axis=1)) ** 2
        HF[a:b] = 10.0 * np.log10(F[:, hm].sum(1) + 1e-12)
        LF[a:b] = 10.0 * np.log10(F[:, lm].sum(1) + 1e-12)

    # Aktiver Sprachpegel im Tieftonband (damit auch sehr leise Studiomikros sauber arbeiten)
    lf_akt = LF[LF > float(np.percentile(LF, 50)) + 4.0]
    lf_glob = float(np.percentile(lf_akt, 85)) if len(lf_akt) >= 10 else float(np.percentile(LF, 85))

    def lfboden(t: float) -> float:
        i = max(0, min(m - 1, int(t * 100)))
        return float(np.percentile(LF[max(0, i - 300):min(m, i + 300)], 15))

    def hfboden(t: float) -> float:
        i = max(0, min(m - 1, int(t * 100)))
        return float(np.percentile(HF[max(0, i - 300):min(m, i + 300)], 15))

    def stueck_von(p):
        return p['id'] if p['id'] < 100000 else (p['id'] - 100000) // 100

    funde = []
    for p in T['schnitt_stuecke']:
        e = float(p.get('ton_b') if p.get('ton_b') is not None else p['src_b'])
        je = max(1, min(m - 2, int(round(e * 100))))
        idx = bisect.bisect_left(WS, e - 0.01)
        nxt = WS[idx] if idx < len(WS) else e + 1.0
        fl, lfl = hfboden(e), lfboden(e)
        vokal_thr = min(lf_glob - 10.0, max(lfl + 22.0, lf_glob - 24.0))

        v = next((j for j in range(je, max(0, je - 40), -1) if LF[j] > vokal_thr), None)
        if v is None:
            continue
        j1 = min(m, v + 15, int((nxt - 0.03) * 100))
        stoss = [j for j in range(v + 1, j1) if HF[j] > fl + 15.0]
        if not stoss:
            continue
        if stoss[0] < je - 1 and stoss[-1] < je:
            continue
        ende = (stoss[-1] + 1) / 100.0
        if ende <= e + 0.005:
            continue

        # Überlappendes letztes Wort bestimmen (nicht blind vorherigen Start nehmen)
        k_w = max(0, bisect.bisect_right(WS, e + 0.02) - 1)
        letzt = W[k_w][2] if W else ''
        sauber = letzt.rstrip('.,!?;:„“"\' ')
        if sauber[-1:].lower() not in set('tdkgpbszxh') or sauber.lower().endswith('ng'):
            continue

        funde.append({
            'stueck': stueck_von(p),
            'bei': round(e, 3),
            'nach': round(ende + 0.03, 3),
            'wort': sauber,
            'dst': p['dst_b'],
            'vokal_ende': round((v + 1) / 100.0, 2),
            'stoss': round(stoss[0] / 100.0, 2),
            'stoss_db': round(float(HF[stoss].max() - fl), 1),
        })

    for f in funde[:25]:
        print(f"  {f['dst']:7.2f}s  Stück {f['stueck']:3}  „{f['wort']}“  {f['bei']:.3f} → {f['nach']:.3f} (+{f['nach'] - f['bei']:.3f} s)")
    print(f'✓ Endlaute gefunden: {len(funde)}')

    if '--schreiben' in sys.argv:
        kp = os.path.join(P, 'studio', 'korrekturen.json')
        K = json.load(open(kp, encoding='utf-8')) if os.path.exists(kp) else {'korrekturen': []}
        K['korrekturen'] = [k for k in K['korrekturen'] if k.get('quelle') != 'auto_endlaut']
        for f in funde:
            K['korrekturen'].append({
                'art': 'endlaut', 'quelle': 'auto_endlaut', 'stueck': f['stueck'],
                'bei': f['bei'], 'nach': f['nach'],
                'grund': f'„{f["wort"]}“: Endlaut hinter Kante {f["bei"]:.3f} gerettet → bis {f["nach"]:.3f}',
            })
        json.dump(K, open(kp, 'w', encoding='utf-8'), ensure_ascii=False, indent=1)


if __name__ == '__main__':
    main()
