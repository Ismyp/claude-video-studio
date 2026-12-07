#!/usr/bin/env python3
"""Findet JEDE Pause zwischen zwei Wörtern – auch mitten in einem Schnittstück – und schreibt sie als
Korrektur art "luecke" (quelle "auto_luecke") in studio/korrekturen.json. Atem zählt als Pause und fliegt raus.

Beinhaltet beide Bugfixes:
1. Überlappungs- statt Mittelpunkt-Filter (woerter_ueberlappend) → kein abgeschnittenes Randwort!
2. Aktive Sprachschwelle (pegel_hilfen.schwellen) → funktioniert auch bei sehr leisen Studiomikros.

Aufruf:
  python3 pausen_in_stuecken.py <projektordner>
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
        sys.exit('Aufruf: python3 pausen_in_stuecken.py <projektordner>')

    P = os.path.abspath(sys.argv[1])
    ST = os.path.join(P, 'studio')
    B = json.load(open(os.path.join(ST, 'timeline_basis.json'), encoding='utf-8'))
    SJ = json.load(open(os.path.join(P, 'schnitt', 'schnitt.json'), encoding='utf-8'))['stuecke']
    D = lade_pegel_5ms(os.path.join(P, 'schnitt', 'ton16k.wav'))
    g_sprache = globaler_sprachpegel(D)
    n_frames = len(D)

    W = woerter_laden(P)
    WS = [w[0] for w in W]

    korr_pfad = os.path.join(ST, 'korrekturen.json')
    KJ = json.load(open(korr_pfad, encoding='utf-8')) if os.path.exists(korr_pfad) else {'korrekturen': []}
    K = [k for k in KJ['korrekturen'] if k.get('quelle') not in ('auto_luecke', 'auto_luecke2')]

    ta = [float(q['src_a']) for q in SJ]
    tb = [float(q['src_b']) for q in SJ]
    for k in K:
        if k.get('art') == 'kante' and 0 <= int(k['stueck']) < len(SJ):
            idx = int(k['stueck'])
            if 'ton_a' in k:
                ta[idx] = float(k['ton_a'])
            if 'ton_b' in k:
                tb[idx] = float(k['ton_b'])
    raus = {int(k['stueck']) for k in K if k.get('art') == 'raus'}

    def ende(w, grenze: float) -> float:
        _, _, thr_e, _, _ = schwellen(D, w[1], global_sprache=g_sprache)
        j = max(0, min(n_frames - 1, int(w[1] * 200)))
        lim = max(0, min(n_frames - 1, int(grenze * 200)))
        mitte = max(0, min(n_frames - 1, int((w[0] + w[1]) / 2.0 * 200)))
        if D[j] > thr_e:
            while j < lim and D[j:min(n_frames, j + 4)].max() > thr_e:
                j += 1
        else:
            while j > mitte and D[j - 1] < thr_e:
                j -= 1
        # Leisen Ausklang (s, ch, t) direkt dran mitnehmen (max. 0,10 s)
        k = j
        while k < lim and k - j < 20 and D[k] > thr_e - 6.0:
            k += 1
        return k / 200.0

    def einsatz(w, grenze: float) -> float:
        _, _, thr_e, thr_a, _ = schwellen(D, w[0], global_sprache=g_sprache)
        j = max(1, min(n_frames - 1, int(w[0] * 200)))
        lim = max(1, min(n_frames - 1, int(grenze * 200)))
        while j > lim and D[max(0, j - 4):j].max() > thr_a:
            j -= 1
        # Leisen Anlaut (f, s, sch, h) direkt davor mitnehmen (max. 0,12 s)
        k = j
        anlaut_thr = max(thr_e - 5.0, thr_a - 10.0)
        while k > lim and j - k < 24 and D[k - 1] > anlaut_thr:
            k -= 1
        return k / 200.0

    def laut_in(a: float, b: float) -> float:
        _, _, _, _, thr_laut = schwellen(D, 0.5 * (a + b), global_sprache=g_sprache)
        i0 = max(0, min(n_frames, int(a * 200)))
        i1 = max(i0, min(n_frames, int(b * 200)))
        run = best = 0
        for v in D[i0:i1]:
            run = run + 1 if v > thr_laut else 0
            if run > best:
                best = run
        return best * 0.005

    aktiv = [i for i in range(len(SJ)) if i not in raus and tb[i] > ta[i]]
    neu, gemeldet, n_in, n_rand = [], [], 0, 0

    for pos, i in enumerate(aktiv):
        ws = woerter_ueberlappend(W, WS, ta[i], tb[i])
        ws2 = []
        for w in ws:
            if ws2 and w[0] < ws2[-1][1] - 0.03 and w[2].lower() == ws2[-1][2].lower():
                continue
            ws2.append(w)
        ws = ws2
        if not ws:
            continue

        text = B['schnitt_stuecke'][i]['text'] if i < len(B['schnitt_stuecke']) else ''

        def luecke(von: float, bis: float, grund: str) -> bool:
            if bis - von < 0.02:
                return False
            laut = laut_in(von, bis)
            if laut > 0.08:
                gemeldet.append(f'Stück {i} {von:.3f}–{bis:.3f}: {laut * 1000:.0f} ms Lautes in der Lücke ({grund}) → geschützt')
                return False
            neu.append({
                'art': 'luecke', 'quelle': 'auto_luecke', 'stueck': i,
                'von': round(von, 3), 'bis': round(bis, 3), 'grund': grund,
            })
            return True

        # 1. Pausen zwischen Wörtern innerhalb des Stücks
        for w, n in zip(ws, ws[1:]):
            a = einsatz(n, (w[0] + w[1]) / 2.0)
            e = ende(w, a)
            if a - e > 0.12:
                if luecke(e + 0.05, a - 0.04, f'Pause {a - e:.2f} s zwischen „{w[2]}“ und „{n[2]}“ → 0,09 s'):
                    n_in += 1

        # 2. Luft / Atem an Stückanfang und Stückende
        vor = aktiv[pos - 1] if pos > 0 else None
        nach = aktiv[pos + 1] if pos + 1 < len(aktiv) else None
        satz_a = vor is not None and vor < len(B['schnitt_stuecke']) and B['schnitt_stuecke'][vor]['text'] == text and bool(text)
        satz_e = nach is not None and nach < len(B['schnitt_stuecke']) and B['schnitt_stuecke'][nach]['text'] == text and bool(text)

        a0 = einsatz(ws[0], max(0.0, ta[i] - 0.001))
        keep_a = 0.04 if satz_a else 0.07
        if a0 - keep_a - ta[i] > 0.03:
            if luecke(ta[i], a0 - keep_a, f'Stückanfang: {a0 - ta[i]:.2f} s vor „{ws[0][2]}“ → {keep_a:.2f} s'):
                n_rand += 1

        e1 = ende(ws[-1], tb[i])
        keep_e = 0.05 if satz_e else 0.10
        if tb[i] - (e1 + keep_e) > 0.03:
            if luecke(e1 + keep_e, tb[i], f'Stückende: {tb[i] - e1:.2f} s nach „{ws[-1][2]}“ → {keep_e:.2f} s'):
                n_rand += 1

    KJ['korrekturen'] = K + neu
    json.dump(KJ, open(korr_pfad, 'w', encoding='utf-8'), ensure_ascii=False, indent=1)
    print(f'✓ Pausen in Stücken geschnitten: {n_in} · Stückränder gestrafft: {n_rand} · geschützt (Lautes): {len(gemeldet)}')
    for g in gemeldet[:10]:
        print('  ', g)


if __name__ == '__main__':
    main()
