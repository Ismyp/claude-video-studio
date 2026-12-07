#!/usr/bin/env python3
"""Misst JEDE Pause im aktuellen Schnitt (studio/timeline.json) anhand der aktiven Sprachschwelle.

Aufruf:
  python3 pausen_messen.py <projektordner> [grenze_s] [timeline.json]
"""
from __future__ import annotations
import bisect
import json
import os
import sys
import numpy as np

HIER = os.path.dirname(os.path.abspath(__file__))
if HIER not in sys.path:
    sys.path.insert(0, HIER)
from pegel_hilfen import lade_pegel_5ms, globaler_sprachpegel, schwellen


def main():
    if len(sys.argv) < 2:
        sys.exit('Aufruf: python3 pausen_messen.py <projektordner> [grenze_s] [timeline.json]')

    P = os.path.abspath(sys.argv[1])
    G = float(sys.argv[2]) if len(sys.argv) > 2 else 0.15
    T = json.load(open(sys.argv[3] if len(sys.argv) > 3 else os.path.join(P, 'studio', 'timeline.json'), encoding='utf-8'))
    D = lade_pegel_5ms(os.path.join(P, 'schnitt', 'ton16k.wav'))
    g_sprache = globaler_sprachpegel(D)
    n_frames = len(D)

    sp_list, zeit, quelle = [], [], []
    for s in T['schnitt_stuecke']:
        ta = float(s.get('ton_a') if s.get('ton_a') is not None else s['src_a'])
        tb = float(s.get('ton_b') if s.get('ton_b') is not None else s['src_b'])
        i0 = max(0, min(n_frames - 1, int(round(ta * 200))))
        i1 = max(i0, min(n_frames, int(round(tb * 200))))
        if i1 <= i0:
            continue
        _, _, thr_e, _, _ = schwellen(D, 0.5 * (ta + tb), global_sprache=g_sprache)
        sp_list.append(D[i0:i1] >= thr_e)
        zeit.append(float(s['dst_a']) + np.arange(i1 - i0) / 200.0)
        quelle.append(ta + np.arange(i1 - i0) / 200.0)

    if not sp_list:
        print('Keine Schnittstücke vorhanden.')
        return

    sprache = np.concatenate(sp_list)
    Z = np.concatenate(zeit)
    Q = np.concatenate(quelle)

    W = T.get('woerter', [])
    WA = [w[0] for w in W]
    pausen = []
    j, n = 0, len(sprache)
    while j < n:
        if sprache[j]:
            j += 1
            continue
        k = j
        while k < n and not sprache[k]:
            k += 1
        if 0 < j and k < n and (k - j) * 0.005 > G:
            t0, t1 = float(Z[j]), float(Z[k - 1]) + 0.005
            i = bisect.bisect_left(WA, t1 - 0.02)
            vor = ' '.join(str(w[2]) for w in W[max(0, i - 3):i])
            nach = ' '.join(str(w[2]) for w in W[i:i + 3])
            im_satz = any(x['t0'] < t0 and x['t1'] > t1 for x in T.get('saetze', []))
            pausen.append((t0, t1 - t0, float(Q[j]), vor, nach, im_satz))
        j = k

    pausen.sort(key=lambda p: -p[1])
    zu = [p for p in pausen if p[1] > (0.12 if p[5] else 0.22) + 0.005]
    print(f'Dauer {T["dauer"]:.1f} s · Pausen > {G:.2f} s: {len(pausen)} · über Grenze (0,12 / 0,22 s): {len(zu)} · > 0,30 s: {sum(p[1] > 0.30 for p in pausen)}')
    for t0, d, q, vor, nach, im in zu[:60]:
        print(f'  {int(t0 // 60)}:{t0 % 60:05.2f}  {d:.2f} s  {"im Satz " if im else "zw. Sätzen"} (Quelle {q:.2f})  …{vor} | {nach}…')


if __name__ == '__main__':
    main()
