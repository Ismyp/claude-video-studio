#!/usr/bin/env python3
"""Millisekunden-Prüfer für Claude Video Studio.

Prüft eine `studio/timeline.json` (und optional ein exportiertes MP4) objektiv:
  1. Existieren Kamera-, Ton- und alle B-Roll-/Bild-Dateien?
  2. Ist die Clip-Dauer von eingeblendeten B-Roll-Videos lang genug?
  3. Gibt es unnatürlich lange Pausen (> 0,45 s) im aktuellen Schnitt (mit aktiver Sprachschwelle)?
  4. Optional auf exportiertem MP4: Audio/Video-Längendifferenz (< 50 ms) und Schwarzbilder.

Schreibt das Ergebnis in `timeline.json["pruefung"]`, damit der Live-Player jeden Hinweis
direkt als klickbaren Marker in der Timeline anzeigt.

Aufruf:
  python3 ms_pruefer.py <projekt_oder_timeline.json> [--mp4 <export.mp4>] [--kein-speichern]
"""
from __future__ import annotations
import argparse
import json
import os
import subprocess
import sys
import numpy as np

HIER = os.path.dirname(os.path.abspath(__file__))
if HIER not in sys.path:
    sys.path.insert(0, HIER)
from pegel_hilfen import lade_pegel_5ms, globaler_sprachpegel, schwellen


def loese_pfad(projekt: str, rel: str) -> str:
    if os.path.isabs(rel):
        return rel
    return os.path.join(projekt, rel)


def pruefe_pausen_live(projekt: str, tl: dict) -> list[dict]:
    """Prüft den aktuellen Schnitt direkt auf schnitt/ton16k.wav (funktioniert ohne vorgerenderte Audio-Datei!)."""
    ton16 = os.path.join(projekt, 'schnitt', 'ton16k.wav')
    if not os.path.exists(ton16):
        return []
    D = lade_pegel_5ms(ton16)
    g_sprache = globaler_sprachpegel(D)
    n_frames = len(D)

    sp_parts, z_parts = [], []
    for s in tl.get('schnitt_stuecke', []):
        ta = float(s.get('ton_a') if s.get('ton_a') is not None else s['src_a'])
        tb = float(s.get('ton_b') if s.get('ton_b') is not None else s['src_b'])
        i0 = max(0, min(n_frames - 1, int(round(ta * 200))))
        i1 = max(i0, min(n_frames, int(round(tb * 200))))
        if i1 <= i0:
            continue
        _, _, thr_e, _, _ = schwellen(D, 0.5 * (ta + tb), global_sprache=g_sprache)
        sp_parts.append(D[i0:i1] >= thr_e)
        z_parts.append(float(s['dst_a']) + np.arange(i1 - i0) / 200.0)

    if not sp_parts:
        return []

    sprache = np.concatenate(sp_parts)
    Z = np.concatenate(z_parts)
    ereignisse = []

    # Start-Stille > 0,10 s
    erster = next((k for k, v in enumerate(sprache) if v), 0)
    if erster * 0.005 > 0.10:
        ereignisse.append({
            't': 0.0, 'schwere': 'warn', 'typ': 'start_stille',
            'text': f'Start-Stille {erster * 5} ms (Tipp: auf ≤ 60 ms kürzen)',
        })

    # Lange Stille > 0,45 s
    j, n = 0, len(sprache)
    while j < n:
        if sprache[j]:
            j += 1
            continue
        k = j
        while k < n and not sprache[k]:
            k += 1
        d = (k - j) * 0.005
        if 0 < j and k < n and d >= 0.45:
            t0 = float(Z[j])
            ereignisse.append({
                't': round(t0, 2), 'schwere': 'warn', 'typ': 'lange_pause',
                'text': f'Pause von {d:.2f} s bei {int(t0 // 60)}:{t0 % 60:05.2f}',
            })
        j = k
    return ereignisse


def pruefe_mp4(mp4_pfad: str) -> list[dict]:
    ereignisse = []
    if not os.path.exists(mp4_pfad):
        return [{'t': 0.0, 'schwere': 'fail', 'typ': 'export_fehlt', 'text': f'Export fehlt: {mp4_pfad}'}]

    r = subprocess.run(
        ['ffprobe', '-v', 'error', '-show_entries', 'stream=codec_type,duration', '-of', 'json', mp4_pfad],
        capture_output=True, text=True,
    )
    streams = json.loads(r.stdout).get('streams', [])
    v = next((s for s in streams if s.get('codec_type') == 'video'), None)
    a = next((s for s in streams if s.get('codec_type') == 'audio'), None)
    if not v or not a:
        return [{'t': 0.0, 'schwere': 'fail', 'typ': 'stream_fehlt', 'text': 'Video- oder Audio-Stream fehlt im MP4'}]

    vd, ad = float(v.get('duration') or 0), float(a.get('duration') or 0)
    if abs(vd - ad) > 0.05:
        ereignisse.append({
            't': round(vd, 2), 'schwere': 'fail', 'typ': 'av_diff',
            'text': f'Video {vd:.3f} s ≠ Audio {ad:.3f} s (Diff {(vd - ad) * 1000:+.0f} ms)',
        })

    bd = subprocess.run(
        ['ffmpeg', '-v', 'info', '-i', mp4_pfad, '-vf', 'blackdetect=d=0.06:pix_th=0.05', '-an', '-f', 'null', '-'],
        capture_output=True, text=True,
    ).stderr
    for line in bd.splitlines():
        if 'black_start:' in line:
            try:
                t0 = float(line.split('black_start:')[1].split()[0])
                dur = float(line.split('black_duration:')[1].split()[0])
                ereignisse.append({
                    't': round(t0, 3), 'schwere': 'fail', 'typ': 'schwarzbild',
                    'text': f'Schwarzbild {dur * 1000:.0f} ms bei {t0:.2f} s',
                })
            except Exception:
                pass
    return ereignisse


def pruefe_timeline(eingabe: str, mp4_pfad: str | None = None, speichern: bool = True) -> dict:
    eingabe = os.path.abspath(eingabe)
    if os.path.isdir(eingabe):
        tl_pfad = os.path.join(eingabe, 'studio', 'timeline.json')
        projekt = eingabe
    else:
        tl_pfad = eingabe
        eltern = os.path.dirname(tl_pfad)
        projekt = os.path.dirname(eltern) if os.path.basename(eltern) == 'studio' else eltern

    tl = json.load(open(tl_pfad, encoding='utf-8'))
    ereignisse = []

    cam = tl.get('kamera_datei')
    if not cam or not os.path.exists(loese_pfad(projekt, cam)):
        ereignisse.append({'t': 0.0, 'schwere': 'fail', 'typ': 'kamera_fehlt', 'text': f'Kameradatei fehlt: {cam}'})

    segs = tl.get('segmente', [])
    for s in segs:
        t0, t1 = float(s['t0']), float(s['t1'])
        dur = t1 - t0
        datei = s.get('datei')
        if datei:
            abs_d = loese_pfad(projekt, datei)
            if not os.path.exists(abs_d):
                ereignisse.append({
                    't': round(t0, 3), 'schwere': 'fail', 'typ': 'datei_fehlt',
                    'text': f'{s["id"]}: Datei fehlt ({datei})',
                })
            elif s.get('art') == 'film':
                cd = float(s.get('clip_dauer', 0.0))
                st0 = float(s.get('src_t0', 0.0))
                if cd > 0 and (cd - st0) + 0.25 < dur:
                    fehl = dur - (cd - st0)
                    ereignisse.append({
                        't': round(t0 + max(0.0, cd - st0), 3), 'schwere': 'warn', 'typ': 'clip_zu_kurz',
                        'text': f'{s["id"]}: Clip {os.path.basename(datei)} ({cd:.1f} s) ist {fehl:.1f} s kürzer als Einblendung ({dur:.1f} s)',
                    })

    ereignisse.extend(pruefe_pausen_live(projekt, tl))
    if mp4_pfad:
        ereignisse.extend(pruefe_mp4(mp4_pfad))

    ereignisse.sort(key=lambda e: (0 if e['schwere'] == 'fail' else 1, e['t']))
    fails = sum(1 for e in ereignisse if e['schwere'] == 'fail')
    warns = sum(1 for e in ereignisse if e['schwere'] == 'warn')
    bericht = {
        'ok': fails == 0,
        'fehler_anzahl': fails,
        'warnungen_anzahl': warns,
        'gepruefte_segmente': len(segs),
        'ereignisse': ereignisse,
    }

    if speichern:
        tl['pruefung'] = bericht
        tmp = tl_pfad + '.tmp'
        json.dump(tl, open(tmp, 'w', encoding='utf-8'), ensure_ascii=False, indent=1)
        os.replace(tmp, tl_pfad)

    status = 'PASS ✓' if fails == 0 else f'FAIL ✗ ({fails} Fehler)'
    print(f'Prüfung: {status} · {warns} Hinweise · {len(segs)} Segmente')
    for e in ereignisse[:12]:
        m = int(e['t'] // 60)
        s = e['t'] - m * 60
        tag = 'FEHLER' if e['schwere'] == 'fail' else 'HINWEIS'
        print(f'  [{tag:7s}] {m:2d}:{s:05.2f}  {e["typ"]:14s}  {e["text"]}')
    return bericht


if __name__ == '__main__':
    ap = argparse.ArgumentParser(description='Millisekunden-Prüfer für Claude Video Studio')
    ap.add_argument('ziel', help='Projektordner oder Pfad zur studio/timeline.json')
    ap.add_argument('--mp4', help='Optional: exportiertes MP4 zusätzlich prüfen')
    ap.add_argument('--kein-speichern', action='store_true')
    args = ap.parse_args()
    b = pruefe_timeline(args.ziel, args.mp4, speichern=not args.kein_speichern)
    sys.exit(0 if b['ok'] else 2)
