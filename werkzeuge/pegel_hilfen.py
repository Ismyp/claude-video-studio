#!/usr/bin/env python3
"""Gemeinsame Pegel- und Wort-Hilfsfunktionen für alle Schnitt-Werkzeuge.

Enthält zwei zentrale Verbesserungen gegenüber naiven Stille-Schwellen:
1. Aktive Sprachschwelle statt reinem Stille-Boden:
   Schwellen werden gleichzeitig am lokalen Grundrauschen UND am aktiven Sprachpegel
   verankert – so funktionieren auch sehr leise Studiomikros (Boden −85 dB, Atem −55 dB)
   und lautere Räume (Boden −45 dB) zuverlässig.
2. Überlappungs- statt Mittelpunkt-Filter für Wörter:
   Ein Wort, das teilweise über eine Schnittkante ragt, wird mitgezählt statt übersehen
   und abgeschnitten.
"""
from __future__ import annotations
import bisect
import json
import os
import wave
import numpy as np


def lade_pegel_5ms(wav_16k_pfad: str) -> np.ndarray:
    """Liest eine 16-kHz-Mono-WAV-Datei und liefert den RMS-Pegel in dBFS je 5 ms (200 Werte/s)."""
    with wave.open(wav_16k_pfad, 'rb') as r:
        raw = r.readframes(r.getnframes())
    x = np.frombuffer(raw, np.int16).astype(np.float32) / 32768.0
    m = len(x) // 80  # 80 Samples @ 16 kHz = 5 ms
    if m == 0:
        return np.array([-90.0], dtype=np.float32)
    frames = x[:m * 80].reshape(m, 80)
    rms = np.sqrt(np.mean(frames ** 2, axis=1) + 1e-12)
    return (20.0 * np.log10(rms + 1e-9)).astype(np.float32)


def globaler_sprachpegel(D: np.ndarray) -> float:
    """Robuster aktiver Sprachpegel (dBFS) über die gesamte Aufnahme."""
    if len(D) == 0:
        return -20.0
    p50 = float(np.percentile(D, 50))
    aktiv = D[D > p50 + 4.0]
    if len(aktiv) >= 40:
        return float(np.percentile(aktiv, 85))
    return float(np.percentile(D, 90))


def schwellen(D: np.ndarray, t: float, fenster_s: float = 15.0, global_sprache: float | None = None):
    """Berechnet (boden, sprachpegel, thr_ende, thr_anfang, thr_laut) rund um Zeit t (s).

    - boden:       lokales 5.-Perzentil (Raumrauschen über ±fenster_s)
    - sprachpegel: lokaler aktiver Sprachpegel (85.-Perzentil der aktiven Frames)
    - thr_ende:    Wortende-Schwelle (klar über Atem/Rauschen, unter normalen Konsonanten)
    - thr_anfang:  Worteinsatz-Schwelle (blendet Einatmen sauber aus)
    - thr_laut:    Schutz-Schwelle für laute ungetaggte Sprache in einer Lücke
    """
    n = len(D)
    i = max(0, min(n - 1, int(round(t * 200))))
    half = int(round(fenster_s * 200))
    seg = D[max(0, i - half):min(n, i + half)]
    if len(seg) < 10:
        seg = D

    boden = float(np.percentile(seg, 5))
    p_glob = global_sprache if global_sprache is not None else globaler_sprachpegel(D)

    # Lokaler aktiver Sprachpegel (alle Frames mindestens 12 dB über Boden)
    lok_aktiv = seg[seg > boden + 12.0]
    if len(lok_aktiv) >= 40:
        sprache = float(np.percentile(lok_aktiv, 85))
    else:
        sprache = p_glob
    # Gegen Ausreißer stabilisieren (z. B. lange Stille-Passage)
    sprache = max(sprache, p_glob - 8.0)

    # Kombiniert Rauschboden-Abstand UND Sprachpegel-Abstand:
    # - Bei sehr leisem Studiomikro (Boden -85, Sprache -20) greift sprache - 26 = -46 dB (Atem bei -55 dB bleibt draußen).
    # - Bei lauterem Raum (Boden -45, Sprache -18) greift min(sprache - 12, boden + 18) = -30 dB.
    thr_ende = min(sprache - 12.0, max(boden + 18.0, sprache - 26.0))
    thr_anfang = min(sprache - 10.0, max(boden + 22.0, sprache - 22.0))
    thr_laut = min(sprache - 8.0, max(boden + 28.0, sprache - 18.0))
    return boden, sprache, thr_ende, thr_anfang, thr_laut


def woerter_laden(projekt: str) -> list[tuple[float, float, str]]:
    """Lädt Quellzeit-Wörter aus schnitt/ctc_woerter.json (oder Fallback schnitt/transkript.json)."""
    ctc_pfad = os.path.join(projekt, 'schnitt', 'ctc_woerter.json')
    raw_list: list[tuple[float, float, str]] = []

    if os.path.exists(ctc_pfad):
        raw = json.load(open(ctc_pfad, encoding='utf-8'))
        if isinstance(raw, dict):
            for ws in raw.values():
                for w in ws:
                    if len(w) >= 3 and str(w[2]).strip():
                        raw_list.append((round(float(w[0]), 3), round(float(w[1]), 3), str(w[2]).strip()))
        elif isinstance(raw, list):
            for w in raw:
                if len(w) >= 3 and str(w[2]).strip():
                    raw_list.append((round(float(w[0]), 3), round(float(w[1]), 3), str(w[2]).strip()))
    else:
        tr_pfad = os.path.join(projekt, 'schnitt', 'transkript.json')
        if os.path.exists(tr_pfad):
            tr = json.load(open(tr_pfad, encoding='utf-8'))
            for w in tr.get('woerter', []):
                if len(w) >= 3 and str(w[2]).strip():
                    raw_list.append((round(float(w[0]), 3), round(float(w[1]), 3), str(w[2]).strip()))

    raw_list.sort(key=lambda x: (x[0], x[1]))
    # Doppelte Einträge an Phrasengrenzen zusammenlegen
    dedup: list[tuple[float, float, str]] = []
    for a, b, txt in raw_list:
        b = max(a + 0.02, b)
        if dedup and abs(a - dedup[-1][0]) < 0.04 and txt.lower() == dedup[-1][2].lower():
            if b > dedup[-1][1]:
                dedup[-1] = (dedup[-1][0], b, dedup[-1][2])
            continue
        dedup.append((a, b, txt))
    return dedup


def woerter_ueberlappend(
    W: list[tuple[float, float, str]],
    WS: list[float],
    a: float,
    b: float,
    rand: float = 0.02,
    min_ueberlappung: float = 0.015,
) -> list[tuple[float, float, str]]:
    """Gibt alle Wörter zurück, die den Bereich [a, b] tatsächlich überlappen.

    Behebt den Mittelpunkt-Bug: Auch Wörter, deren Mitte knapp außerhalb der Kante liegt,
    die aber hörbar ins Stück hineinragen, werden zuverlässig erfasst.
    """
    if not W or b <= a:
        return []
    i0 = max(0, bisect.bisect_left(WS, a - 1.0))
    i1 = bisect.bisect_right(WS, b + rand + 0.05)
    out: list[tuple[float, float, str]] = []
    for wa, wb, txt in W[i0:i1]:
        if wb < a - rand:
            continue
        if wa > b + rand:
            break
        ov = min(wb, b + rand) - max(wa, a - rand)
        mid = 0.5 * (wa + wb)
        if ov >= min_ueberlappung or (a - rand <= mid <= b + rand):
            out.append((wa, wb, txt))
    return out
