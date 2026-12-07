#!/usr/bin/env python3
"""Zweiter Durchgang nach pausen_in_stuecken.py: misst den aktuellen Schnitt mit aktiver Sprachschwelle
und kürzt jede Pause über der Zielgrenze (im Satz 0,12 s, zwischen Sätzen 0,22 s) in ihrer Mitte auf
0,10 bzw. 0,20 s (Korrektur art "luecke", quelle "auto_luecke2").

Aufruf:
  python3 pausen_nachschnitt.py <projektordner> [timeline.json]
"""
from __future__ import annotations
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
        sys.exit('Aufruf: python3 pausen_nachschnitt.py <projektordner> [timeline.json]')

    P = os.path.abspath(sys.argv[1])
    tl_pfad = sys.argv[2] if len(sys.argv) > 2 else os.path.join(P, 'studio', 'timeline.json')
    T = json.load(open(tl_pfad, encoding='utf-8'))
    D = lade_pegel_5ms(os.path.join(P, 'schnitt', 'ton16k.wav'))
    g_sprache = globaler_sprachpegel(D)
    n_frames = len(D)

    SP, Z, Q, S = [], [], [], []
    for s in T['schnitt_stuecke']:
        ta = float(s.get('ton_a') if s.get('ton_a') is not None else s['src_a'])
        tb = float(s.get('ton_b') if s.get('ton_b') is not None else s['src_b'])
        i0 = max(0, min(n_frames - 1, int(round(ta * 200))))
        i1 = max(i0, min(n_frames, int(round(tb * 200))))
        if i1 <= i0:
            continue
        _, _, thr_e, _, _ = schwellen(D, 0.5 * (ta + tb), global_sprache=g_sprache)
        eltern = s['id'] if s['id'] < 100000 else (s['id'] - 100000) // 100
        SP.append(D[i0:i1] >= thr_e)
        Z.append(float(s['dst_a']) + np.arange(i1 - i0) / 200.0)
        Q.append(ta + np.arange(i1 - i0) / 200.0)
        S.append(np.full(i1 - i0, eltern))

    if not SP:
        print('Nachschnitt: 0 Pausen')
        return

    sp = np.concatenate(SP)
    Z = np.concatenate(Z)
    Q = np.concatenate(Q)
    S = np.concatenate(S)

    korr_pfad = os.path.join(P, 'studio', 'korrekturen.json')
    KJ = json.load(open(korr_pfad, encoding='utf-8'))
    KJ['korrekturen'] = [k for k in KJ['korrekturen'] if k.get('quelle') != 'auto_luecke2']
    neu = []

    j, n = 0, len(sp)
    while j < n:
        if sp[j]:
            j += 1
            continue
        k = j
        while k < n and not sp[k]:
            k += 1
        d = (k - j) * 0.005
        if 0 < j and k < n:
            t0, t1 = float(Z[j]), float(Z[k - 1]) + 0.005
            im = any(x['t0'] < t0 and x['t1'] > t1 for x in T.get('saetze', []))
            if d > (0.12 if im else 0.22) + 0.005:
                weg = d - (0.10 if im else 0.20)
                mitte = (j + k) // 2
                h = int(round(weg * 100))
                a, b = max(j + 1, mitte - h), min(k - 1, mitte + h)
                if b > a and S[a] != S[b - 1]:
                    naht = next((x for x in range(a, b) if S[x] != S[a]), a)
                    if naht - j >= k - naht:
                        a, b = max(j + 2, naht - 2 * h), naht
                    else:
                        a, b = naht, min(k - 2, naht + 2 * h)
                if b - a >= 2 and S[a] == S[b - 1]:
                    neu.append({
                        'art': 'luecke', 'quelle': 'auto_luecke2', 'stueck': int(S[a]),
                        'von': round(float(Q[a]), 3), 'bis': round(float(Q[b - 1]) + 0.005, 3),
                        'grund': f'Nachschnitt: Pause {d:.2f} s bei {t0:.2f} ({"im Satz" if im else "zw. Sätzen"}) → {d - (b - a) * 0.005:.2f} s',
                    })
        j = k

    KJ['korrekturen'] += neu
    json.dump(KJ, open(korr_pfad, 'w', encoding='utf-8'), ensure_ascii=False, indent=1)
    print(f'✓ Nachschnitt: {len(neu)} Pausen gekürzt')


if __name__ == '__main__':
    main()
