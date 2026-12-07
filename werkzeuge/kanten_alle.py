#!/usr/bin/env python3
"""Setzt JEDE Stückkante wortgenau (5-ms-Pegel + Wort-Zeitstempel) und schreibt die Kanten als
Korrekturen in studio/korrekturen.json (art "kante", quelle "auto"). Von Hand gesetzte Kanten bleiben erhalten.

Beinhaltet beide wichtigen Bugfixes:
1. Überlappungs- statt Mittelpunkt-Filter (woerter_ueberlappend) → kein abgeschnittenes Randwort!
2. Aktive Sprachschwelle statt reinem Stille-Boden (pegel_hilfen.schwellen) → funktioniert auch bei
   sehr leisen Studiomikros ohne Atem mitzunehmen.

Aufruf:
  python3 kanten_alle.py <projektordner>
"""
from __future__ import annotations
import json
import os
import sys

HIER = os.path.dirname(os.path.abspath(__file__))
if HIER not in sys.path:
    sys.path.insert(0, HIER)
from pegel_hilfen import lade_pegel_5ms, globaler_sprachpegel, schwellen, woerter_laden, woerter_ueberlappend


def main():
    if len(sys.argv) < 2:
        sys.exit('Aufruf: python3 kanten_alle.py <projektordner>')

    P = os.path.abspath(sys.argv[1])
    ST = os.path.join(P, 'studio')
    SJ = json.load(open(os.path.join(P, 'schnitt', 'schnitt.json'), encoding='utf-8'))['stuecke']
    D = lade_pegel_5ms(os.path.join(P, 'schnitt', 'ton16k.wav'))
    g_sprache = globaler_sprachpegel(D)
    n_frames = len(D)

    W = woerter_laden(P)
    WS = [w[0] for w in W]

    korr_pfad = os.path.join(ST, 'korrekturen.json')
    K = json.load(open(korr_pfad, encoding='utf-8')) if os.path.exists(korr_pfad) else {'korrekturen': []}
    hand = {
        (k['stueck'], f)
        for k in K['korrekturen']
        if k.get('art') == 'kante' and k.get('quelle') != 'auto'
        for f in ('ton_a', 'ton_b')
        if f in k
    }
    K['korrekturen'] = [k for k in K['korrekturen'] if k.get('quelle') != 'auto']

    def lv(a: float, b: float) -> float:
        i0 = max(0, min(n_frames - 1, int(a * 200)))
        i1 = max(i0 + 1, min(n_frames, int(b * 200)))
        return float(D[i0:i1].max())

    def laut_ende(t: float) -> float:
        """Ende des zusammenhängenden Lauts ab t anhand aktiver Sprachschwelle, max. +0,35 s."""
        _, _, thr_e, _, _ = schwellen(D, t, global_sprache=g_sprache)
        j = max(0, min(n_frames - 1, int(t * 200)))
        lim = min(n_frames - 1, int((t + 0.35) * 200))
        while j < lim and D[j:min(n_frames, j + 4)].max() > thr_e:
            j += 1
        return j / 200.0

    def laut_anfang(t: float) -> float:
        """Einsatz des Worts rückwärts ab t anhand aktiver Sprachschwelle (Atem bleibt draußen), max. −0,35 s."""
        _, _, _, thr_a, _ = schwellen(D, t, global_sprache=g_sprache)
        j = max(1, min(n_frames - 1, int(t * 200)))
        lim = max(4, int((t - 0.35) * 200))
        while j > lim and D[max(0, j - 4):j].max() > thr_a:
            j -= 1
        return j / 200.0

    n_ab = n_ae = n_p = 0
    for i in range(len(SJ) - 1):
        s, n = SJ[i], SJ[i + 1]
        ws = woerter_ueberlappend(W, WS, s['src_a'], s['src_b'])
        wn = woerter_ueberlappend(W, WS, n['src_a'], n['src_b'])
        if not ws or not wn:
            continue

        im_satz = (s.get('text', '') == n.get('text', '') and bool(s.get('text', '')))
        letzt, erst = ws[-1], wn[0]
        tb, ta = float(s['src_b']), float(n['src_a'])
        _, _, thr_e_b, _, _ = schwellen(D, tb, global_sprache=g_sprache)
        _, _, thr_e_a, _, _ = schwellen(D, ta, global_sprache=g_sprache)

        e = max(laut_ende(min(tb, letzt[1])), laut_ende(tb) if lv(tb - 0.01, tb) > thr_e_b - 6.0 else 0.0)
        a = min(laut_anfang(max(ta, erst[0])), laut_anfang(ta) if lv(ta, ta + 0.01) > thr_e_a - 6.0 else 1e9)
        luft_e, luft_a = (0.04, 0.03) if im_satz else (0.08, 0.05)

        nb, na = tb, ta
        if (i, 'ton_b') not in hand:
            if tb < e + 0.01:
                nb = round(e + 0.01, 3)
                n_ae += 1
            elif tb - e > luft_e + 0.03:
                nb = round(e + luft_e, 3)
                n_p += 1
        if (i + 1, 'ton_a') not in hand:
            if ta > a - 0.01:
                na = round(a - 0.01, 3)
                n_ab += 1
            elif a - ta > luft_a + 0.03:
                na = round(a - luft_a, 3)
                n_p += 1

        # Niemals ins benachbarte Stück oder über das Stück hinaus ziehen
        nb = max(float(s['src_a']) + 0.04, nb)
        na = min(float(n['src_b']) - 0.04, na)

        if abs(nb - tb) > 0.004:
            K['korrekturen'].append({
                'art': 'kante', 'quelle': 'auto', 'stueck': i, 'ton_b': nb,
                'grund': f'„{letzt[2]}“ klingt bis {e:.3f} (Pegel), Kante {tb:.3f} → {nb:.3f}',
            })
        if abs(na - ta) > 0.004:
            K['korrekturen'].append({
                'art': 'kante', 'quelle': 'auto', 'stueck': i + 1, 'ton_a': na,
                'grund': f'„{erst[2]}“ setzt bei {a:.3f} ein (Pegel), Kante {ta:.3f} → {na:.3f}',
            })

    json.dump(K, open(korr_pfad, 'w', encoding='utf-8'), ensure_ascii=False, indent=1)
    print(f'✓ Kanten (5 ms): Wortende verlängert {n_ae} · Wortanfang vorgezogen {n_ab} · zu viel Luft gekürzt {n_p}')


if __name__ == '__main__':
    main()
