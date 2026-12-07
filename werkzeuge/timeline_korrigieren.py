#!/usr/bin/env python3
"""Nicht-destruktiver Timeline-Builder für Claude Video Studio (< 1 Sekunde, ohne Neurendern!).

Eingang:
  <projekt>/studio/timeline_basis.json   (Ausgangszustand, wird nie verändert)
  <projekt>/studio/korrekturen.json      (Alle Schnitte, Pausen, Zooms, B-Rolls)
Ausgang:
  <projekt>/studio/timeline.json         (Live-Player lädt sie sofort automatisch neu!)

Unterstützte Korrektur-Arten in studio/korrekturen.json ({"korrekturen": [...]}):
  {"art": "kante", "stueck": 7, "ton_a": 167.05, "ton_b": 168.19, "grund": "..."}
      → Stückränder in Quellzeit anpassen
  {"art": "raus", "stueck": 7, "grund": "..."}
      → Ganzes Schnittstück entfernen (z. B. Satz/Versprecher raus)
  {"art": "luecke", "stueck": 7, "von": 170.2, "bis": 170.5, "grund": "..."}
      → Pause, Atem oder Versprecher mitten in einem Stück herausschneiden (Quellzeit)
  {"art": "endlaut", "stueck": 7, "bei": 170.2, "nach": 170.31, "grund": "..."}
      → Abgeschnittenen Endlaut (t/k/p/s) retten
  {"art": "zoom", "von": 24.0, "bis": 28.5, "zoom": 1.14, "grund": "..."}
      → Kamera-Zoom im Bereich [von, bis] (NEUE Schnittzeit in Sekunden)
  {"art": "zoom_an_naehten", "zoom": 1.12, "grund": "..."}
      → Wechselt an jedem Vollbild-Schnitt zwischen 1.0x und zoom (klassischer YouTube-Jumpcut)
  {"art": "broll", "von": 190.0, "bis": 225.0, "datei": "broll/screen.mp4",
   "zustand": "randlos", "src_t0": 0.0, "kamera_position": "rechts", "uebergang": "wisch", "grund": "..."}
      → Blendet Bildschirmaufnahme, B-Roll-Video oder Bild im Bereich [von, bis] (NEUE Schnittzeit) ein!
        zustand: "randlos" (Vollbild-Inhalt) | "klein" (Inhalt + Kamera-Box) | "fenster" (gerahmt) | "voll_karte" (Kamera + Karte)
  {"art": "einblendung", ...}   Alias für "broll"
  {"art": "kapitel", "t0": 60.0, "titel": "Schritt 1", "grund": "..."}
      → Kapitelmarke in der Timeline setzen (NEUE Schnittzeit)
  {"art": "segment", "id": "seg_000", "felder": {...}, "grund": "..."}
      → Einzelne Felder eines Segments direkt setzen
  {"art": "karte", "id": "seg_000", "wort": "...", "nahe": 10.0, "datei": "...", "src_t0": 0.0, "was": "..."}
      → Kamera bleibt groß, ab dem Wort gleitet rechts eine Karte herein
  {"art": "montage", "id": "seg_000", "teile": [...]}
      → Mehrere Clips mit Wechsel exakt auf Worteinsätzen
  {"art": "feld", "name": "...", "wert": ...}
      → Beliebiges Top-Level-Feld der Timeline setzen (z. B. "titel", "tempo")

Aufruf:
  python3 timeline_korrigieren.py <projektordner> [ausgabe_timeline.json]
"""
from __future__ import annotations
import bisect
import json
import os
import subprocess
import sys

HIER = os.path.dirname(os.path.abspath(__file__))
if HIER not in sys.path:
    sys.path.insert(0, HIER)
from pegel_hilfen import lade_pegel_5ms, globaler_sprachpegel, schwellen, woerter_laden, woerter_ueberlappend


def clip_dauer_messen(abs_pfad: str) -> float:
    if not os.path.exists(abs_pfad):
        return 0.0
    ext = os.path.splitext(abs_pfad)[1].lower()
    if ext in ('.png', '.jpg', '.jpeg', '.webp', '.heic'):
        return 0.0
    try:
        r = subprocess.run(
            ['ffprobe', '-v', 'error', '-show_entries', 'format=duration', '-of', 'default=noprint_wrappers=1:nokey=1', abs_pfad],
            capture_output=True, text=True,
        )
        return round(float(r.stdout.strip()), 3)
    except Exception:
        return 0.0


def main():
    if len(sys.argv) < 2:
        sys.exit('Aufruf: python3 timeline_korrigieren.py <projektordner> [ausgabe.json]')

    PROJ = os.path.abspath(sys.argv[1])
    ST = os.path.join(PROJ, 'studio')
    basis_pfad = os.path.join(ST, 'timeline_basis.json')
    if not os.path.exists(basis_pfad):
        sys.exit(f'Fehlt: {basis_pfad} (zuerst rohschnitt.py oder neues_projekt.py ausführen)')

    B = json.load(open(basis_pfad, encoding='utf-8'))
    korr_pfad = os.path.join(ST, 'korrekturen.json')
    K = json.load(open(korr_pfad, encoding='utf-8')).get('korrekturen', []) if os.path.exists(korr_pfad) else []
    SJ = json.load(open(os.path.join(PROJ, 'schnitt', 'schnitt.json'), encoding='utf-8'))['stuecke']
    tempo = float(B.get('tempo') or 1.0)
    if len(SJ) != len(B['schnitt_stuecke']):
        sys.exit(f'Anzahl Stücke in schnitt.json ({len(SJ)}) ≠ timeline_basis.json ({len(B["schnitt_stuecke"])}).')

    # 1. Stücke mit Tonzeiten aufbauen
    alt = B['schnitt_stuecke']
    neu = []
    for i, (s, q) in enumerate(zip(alt, SJ)):
        neu.append({
            'id': s['id'],
            'text': s.get('text', ''),
            'ton_a': float(q['src_a']),
            'ton_b': float(q['src_b']),
            'lippe': float(s['src_a']) - float(q['src_a']),
            'bett_a': float(s['dst_a']),
            'alt_dst_a': float(s['dst_a']),
            'alt_dst_b': float(s['dst_b']),
        })

    for k in K:
        if k.get('art') == 'kante':
            idx = int(k['stueck'])
            if 0 <= idx < len(neu):
                s = neu[idx]
                if 'ton_a' in k:
                    s['bett_a'] += float(k['ton_a']) - s['ton_a']
                    s['ton_a'] = float(k['ton_a'])
                if 'ton_b' in k:
                    s['ton_b'] = float(k['ton_b'])

    raus = {int(k['stueck']) for k in K if k.get('art') == 'raus' and 0 <= int(k['stueck']) < len(neu)}
    for i in raus:
        neu[i]['ton_b'] = neu[i]['ton_a']

    luecken: dict[int, list[tuple[float, float]]] = {}
    for k in K:
        if k.get('art') == 'luecke':
            idx = int(k['stueck'])
            if 0 <= idx < len(neu):
                luecken.setdefault(idx, []).append((float(k['von']), float(k['bis'])))

    for k in K:
        if k.get('art') != 'endlaut':
            continue
        idx = int(k['stueck'])
        if not (0 <= idx < len(neu)):
            continue
        s = neu[idx]
        bei, nach = float(k['bei']), float(k['nach'])
        if abs(s['ton_b'] - bei) < 0.012:
            s['ton_b'] = max(s['ton_b'], nach)
        L_list = luecken.get(idx, [])
        for n, (von, bis) in enumerate(L_list):
            if abs(von - bei) < 0.012:
                L_list[n] = (min(max(von, nach), bis), bis)

    teile = []
    for i, s in enumerate(neu):
        s['teile'] = []
        if s['ton_b'] <= s['ton_a']:
            continue
        a = s['ton_a']
        for von, bis in sorted(luecken.get(i, [])):
            von, bis = max(von, s['ton_a']), min(bis, s['ton_b'])
            if bis - von < 0.005:
                continue
            if von <= a:
                a = max(a, bis)
                continue
            s['teile'].append([a, von])
            a = bis
        s['teile'].append([a, s['ton_b']])
        for n, (x, y) in enumerate(s['teile']):
            if y - x < 0.005:
                continue
            teile.append({
                'eltern': i,
                'id': s['id'] if n == 0 else 100000 + s['id'] * 100 + n,
                'text': s['text'],
                'ton_a': round(x, 4),
                'ton_b': round(y, 4),
                'lippe': s['lippe'],
                'bett_a': s['bett_a'] + (x - s['ton_a']),
            })

    t = 0.0
    for p in teile:
        p['dst_a'] = round(t, 4)
        t += (p['ton_b'] - p['ton_a']) / tempo
        p['dst_b'] = round(t, 4)

    for i, s in enumerate(neu):
        eig = [p for p in teile if p['eltern'] == i]
        s['eig'] = eig
        if eig:
            s['dst_a'], s['dst_b'] = eig[0]['dst_a'], eig[-1]['dst_b']
        else:
            vor = [p for p in teile if p['eltern'] < i]
            s['dst_a'] = s['dst_b'] = vor[-1]['dst_b'] if vor else 0.0

    dauer = round(t, 4)

    def quelle_zu_neu(s, q: float) -> float:
        if not s['eig']:
            return s['dst_a']
        for p in s['eig']:
            if q < p['ton_a']:
                return p['dst_a']
            if q <= p['ton_b']:
                return round(p['dst_a'] + (q - p['ton_a']) / tempo, 4)
        return s['eig'][-1]['dst_b']

    alt_starts = [s['alt_dst_a'] for s in neu]

    def neu_zeit(t_alt: float) -> float:
        if not neu:
            return 0.0
        i = max(0, bisect.bisect_right(alt_starts, t_alt + 1e-6) - 1)
        s = neu[i]
        if abs(t_alt - s['alt_dst_a']) < 1e-4:
            return s['dst_a']
        q = float(SJ[i]['src_a']) + (t_alt - s['alt_dst_a']) * tempo
        return quelle_zu_neu(s, q)

    # 2. Wörter mit Überlappungs-Filter auf die neue Schnittzeit projizieren (Bugfix!)
    src = woerter_laden(PROJ)
    WS = [w[0] for w in src]
    woerter = []
    for s in teile:
        for a, b, w in woerter_ueberlappend(src, WS, s['ton_a'], s['ton_b']):
            ta = s['dst_a'] + max(0.0, a - s['ton_a']) / tempo
            tb = s['dst_a'] + min(s['ton_b'] - s['ton_a'], max(0.02, b - s['ton_a'])) / tempo
            woerter.append([round(ta, 3), round(max(ta + 0.02, tb), 3), w, a, s])
    woerter.sort(key=lambda x: x[0])

    # Aktiver Sprachpegel für exakte Worteinsätze (lazy geladen)
    _pegel_cache = {'D': None, 'g': None}

    def _pegel():
        if _pegel_cache['D'] is None:
            D = lade_pegel_5ms(os.path.join(PROJ, 'schnitt', 'ton16k.wav'))
            _pegel_cache['D'] = D
            _pegel_cache['g'] = globaler_sprachpegel(D)
        return _pegel_cache['D'], _pegel_cache['g']

    def wort_einsatz(wort: str, nahe: float) -> float:
        import numpy as np
        D, g = _pegel()
        treffer = [x for x in woerter if x[2].lower().strip('.,!?;:') == wort.lower().strip('.,!?;:')]
        if not treffer:
            return round(nahe, 3)
        k = min(treffer, key=lambda x: abs(x[0] - nahe))
        q, s = k[3], k[4]
        i = max(1, min(len(D) - 1, int(q * 200)))
        _, _, _, thr_a, _ = schwellen(D, q, global_sprache=g)
        vor = [x[1] for x in src if x[1] <= q + 1e-6 and x[0] < q - 1e-6]
        grenze = max(q - 0.2, max(vor) if vor else q - 0.2)
        j = i
        lim = max(4, int(grenze * 200))
        while j > lim and D[max(0, j - 4):j].max() > thr_a:
            j -= 1
        win_a = max(0, j - 12)
        j = win_a + int(np.argmin(D[win_a:j + 1]))
        q_neu = max(s['ton_a'], j / 200.0)
        return round(s['dst_a'] + (q_neu - s['ton_a']) / tempo, 3)

    # 3. Segmente auf neue Zeit projizieren
    T = dict(B)
    T['projekt_pfad'] = '.'
    T['schnitt_stuecke'] = [
        {
            'id': s['id'],
            'text': s['text'],
            'dst_a': s['dst_a'],
            'dst_b': s['dst_b'],
            'src_a': round(s['ton_a'] + s['lippe'], 4),
            'src_b': round(s['ton_b'] + s['lippe'], 4),
            'ton_a': s['ton_a'],
            'ton_b': s['ton_b'],
            'bett_a': round(s['bett_a'], 4),
        }
        for s in teile
    ]

    segs = []
    for g in B.get('segmente', []):
        g = dict(g)
        a = neu_zeit(float(g['t0']))
        b = dauer if float(g['t1']) >= float(B['dauer']) - 1e-3 else neu_zeit(float(g['t1']))
        if b <= a + 0.01:
            continue
        g['t0'], g['t1'] = a, b
        segs.append(g)

    if not segs and dauer > 0.05:
        segs = [{
            'id': 'seg_000', 't0': 0.0, 't1': dauer, 'zustand': 'voll', 'datei': None,
            'art': 'kamera', 'src_t0': 0.0, 'src_rate': 1.0, 'clip_dauer': 0.0,
            'zeit_punkte': [], 'satz_nr': 1, 'kapitel': 'Start', 'hinweis': 'Kamera (Vollbild)', 'locked': False,
        }]

    # Segment-Feld-Updates
    for k in K:
        if k.get('art') == 'segment':
            for g in segs:
                if g['id'] == k['id']:
                    g.update(k['felder'])

    # B-Roll / Bildschirmaufnahme / Bild einblenden ("broll" oder "einblendung")
    broll_nr = 0
    for k in K:
        if k.get('art') not in ('broll', 'einblendung'):
            continue
        broll_nr += 1
        von = max(0.0, float(k['von']))
        bis = min(dauer, float(k['bis']))
        if bis <= von + 0.02:
            continue
        datei = str(k['datei'])
        abs_datei = datei if os.path.isabs(datei) else os.path.join(PROJ, datei)
        ext = os.path.splitext(datei)[1].lower()
        art = 'bild' if ext in ('.png', '.jpg', '.jpeg', '.webp', '.heic') else k.get('typ', 'film')
        zustand = k.get('zustand', 'randlos')
        src_t0 = float(k.get('src_t0', 0.0))
        cd = float(k.get('clip_dauer') or clip_dauer_messen(abs_datei))
        aus = []
        for g in segs:
            if g['t1'] <= von + 1e-3 or g['t0'] >= bis - 1e-3:
                aus.append(g)
                continue
            if g['t0'] < von - 0.01:
                aus.append(dict(g, t1=round(von, 4), id=f"{g['id']}_vor{broll_nr}"))
            ov_a, ov_b = max(g['t0'], von), min(g['t1'], bis)
            if ov_b > ov_a + 0.01:
                neu_seg = {
                    'id': f'broll_{broll_nr:02d}_{int(ov_a * 1000)}',
                    't0': round(ov_a, 4),
                    't1': round(ov_b, 4),
                    'zustand': zustand,
                    'datei': datei,
                    'art': art,
                    'src_t0': round(src_t0 + (ov_a - von), 3),
                    'src_rate': 1.0,
                    'clip_dauer': cd,
                    'zeit_punkte': [],
                    'satz_nr': g.get('satz_nr', 1),
                    'kapitel': g.get('kapitel', ''),
                    'hinweis': k.get('grund') or f'B-Roll: {os.path.basename(datei)}',
                    'locked': False,
                }
                if k.get('kamera_position'):
                    neu_seg['kamera_position'] = k['kamera_position']
                if k.get('uebergang') and abs(ov_a - von) < 0.02:
                    neu_seg['uebergang'] = k['uebergang']
                if k.get('uebergang_s'):
                    neu_seg['uebergang_s'] = float(k['uebergang_s'])
                aus.append(neu_seg)
            if g['t1'] > bis + 0.01:
                aus.append(dict(g, t0=round(bis, 4), id=f"{g['id']}_nach{broll_nr}"))
        segs = aus

    # Zoom-Korrekturen
    for k in K:
        if k.get('art') != 'zoom':
            continue
        von, bis, z_val = float(k['von']), float(k['bis']), float(k.get('zoom', 1.12))
        aus = []
        for g in segs:
            if g['zustand'] == 'voll' and g['t0'] < bis - 1e-3 and g['t1'] > von + 1e-3:
                for x0, x1, z in ((g['t0'], von, None), (max(g['t0'], von), min(g['t1'], bis), z_val), (bis, g['t1'], None)):
                    if x1 - x0 > 0.01:
                        h = dict(g, t0=round(x0, 4), t1=round(x1, 4))
                        h['id'] = g['id'] + ('' if z is None and x0 == g['t0'] else f'_z{int(x0 * 1000)}')
                        if z:
                            h['kamera_zoom'] = z
                        aus.append(h)
            else:
                aus.append(g)
        segs = aus

    # Automatische Zoom-Wechsel an Vollbild-Schnittnähten
    if any(k.get('art') == 'zoom_an_naehten' for k in K):
        zk = next(k for k in K if k.get('art') == 'zoom_an_naehten')
        naehte = [x['dst_a'] for x in T['schnitt_stuecke'][1:]]
        aus = []
        for g in segs:
            if g['zustand'] != 'voll' or g.get('kamera_zoom'):
                aus.append(g)
                continue
            innen = [n for n in naehte if g['t0'] + 0.02 < n < g['t1'] - 0.02]
            if not innen:
                aus.append(g)
                continue
            grenzen = [g['t0']] + innen + [g['t1']]
            for j in range(len(grenzen) - 1):
                h = dict(g, t0=round(grenzen[j], 4), t1=round(grenzen[j + 1], 4), id=g['id'] + ('' if j == 0 else f'_n{j}'))
                if j % 2 == 1:
                    h['kamera_zoom'] = float(zk.get('zoom', 1.12))
                aus.append(h)
        segs = aus

    # Karte rechts neben Vollbild-Kamera
    for k in K:
        if k.get('art') != 'karte':
            continue
        aus = []
        for g in segs:
            if g['id'] != k['id']:
                aus.append(g)
                continue
            ab = round(max(g['t0'], wort_einsatz(k['wort'], float(k['nahe'])) - float(k.get('vor', 0.12))), 3)
            if ab > g['t0'] + 0.01:
                aus.append(dict(g, t1=ab))
            aus.append(dict(
                g, id=g['id'] + '_k', t0=ab, zustand='voll_karte', datei=k['datei'], art='film',
                src_t0=float(k.get('src_t0', 0.0)), src_rate=1.0, clip_dauer=float(k.get('clip_dauer', 0.0)),
                zeit_punkte=[], hinweis=f'Karte rechts: {k.get("was", os.path.basename(k["datei"]))}', locked=False,
            ))
        segs = aus

    # Montage mehrerer Clips auf Worteinsätzen
    for k in K:
        if k.get('art') != 'montage':
            continue
        aus = []
        for g in segs:
            if g['id'] != k['id']:
                aus.append(g)
                continue
            grenzen = [g['t0']] + [wort_einsatz(t_item['wort'], float(t_item['nahe'])) for t_item in k['teile'][1:]] + [g['t1']]
            for j, t_item in enumerate(k['teile']):
                a_m, b_m = grenzen[j], grenzen[j + 1]
                if b_m <= a_m + 0.01:
                    continue
                zu = t_item.get('zustand', k.get('zustand', 'randlos'))
                st0 = t_item.get('src_t0', 0.0)
                if st0 == 'weiter' and aus:
                    v = aus[-1]
                    st0 = round(float(v['src_t0']) + (a_m - float(v['t0'])), 3)
                else:
                    st0 = float(st0)
                aus.append({
                    'id': f"{g['id']}_m{j + 1}", 't0': round(a_m, 4), 't1': round(b_m, 4),
                    'zustand': zu, 'datei': t_item['datei'], 'art': 'film',
                    'src_t0': st0, 'src_rate': 1.0, 'clip_dauer': float(t_item.get('clip_dauer', 0.0)),
                    'zeit_punkte': [], 'satz_nr': g.get('satz_nr', 1), 'kapitel': g.get('kapitel', ''),
                    'hinweis': t_item.get('was') or os.path.basename(t_item['datei']), 'locked': False,
                })
        segs = aus

    # Sätze neu aufbauen (aus erhaltenen Stücken, damit jeder Satz exakt klickbar im Player ist!)
    saetze = []
    for s in B.get('saetze', []):
        na = neu_zeit(float(s['t0']))
        nb = neu_zeit(float(s['t1']))
        if nb > na + 0.04:
            saetze.append(dict(s, nr=len(saetze) + 1, t0=round(na, 3), t1=round(nb, 3)))

    # Kapitel (Basis + benutzerdefinierte aus korrekturen.json)
    kapitel = [dict(kap, t0=round(neu_zeit(float(kap['t0'])), 3)) for kap in B.get('kapitel', [])]
    for k in K:
        if k.get('art') == 'kapitel':
            kapitel.append({'titel': str(k['titel']), 't0': round(float(k['t0']), 3)})
    kapitel.sort(key=lambda x: x['t0'])

    T['segmente'] = [g for g in segs if g['t1'] > g['t0'] + 0.01]
    T['saetze'] = saetze
    T['kapitel'] = kapitel
    T['woerter'] = [x[:3] for x in woerter]
    T['woerter_quelle'] = 'ueberlappend_tonzeit'
    T['dauer'] = dauer

    stimme_rel = 'studio/ton/stimme_quelle.wav'
    T['stimme_datei'] = stimme_rel if os.path.exists(os.path.join(PROJ, stimme_rel)) else B.get('stimme_datei')
    bett_rel = B.get('bett_datei')
    T['bett_datei'] = bett_rel if (bett_rel and os.path.exists(os.path.join(PROJ, bett_rel))) else None

    for k in K:
        if k.get('art') == 'feld':
            T[k['name']] = k['wert']
        elif k.get('art') == 'bett':
            T['bett_datei'] = k['datei']
            for s in T['schnitt_stuecke']:
                s['bett_a'] = s['dst_a']

    T['korrekturen_anzahl'] = len(K)

    ziel = os.path.abspath(sys.argv[2]) if len(sys.argv) > 2 else os.path.join(ST, 'timeline.json')
    tmp = ziel + '.tmp'
    json.dump(T, open(tmp, 'w', encoding='utf-8'), ensure_ascii=False, indent=1)
    os.replace(tmp, ziel)
    print(f'✓ timeline.json: {len(K)} Korrekturen · Dauer {dauer:.2f} s (vorher {B["dauer"]:.2f} s) · {len(woerter)} Wörter · {len(T["segmente"])} Segmente')


if __name__ == '__main__':
    main()
