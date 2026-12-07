#!/usr/bin/env python3
"""Ton-Extraktion, Schnitt-Assembly (6-ms-Rampen) und Studio-Mastering (−14 LUFS, zweistufig linear).

Modi:
  1. Rohaufnahme extrahieren + Live-Stimmquelle mastern:
     python3 ton_mastern.py --quelle <video.mp4> --projekt <projektordner>
     Erzeugt:
       schnitt/ton48k.wav            48 kHz 24-Bit Mono (Basis für Schnitt & Endlaute)
       schnitt/ton16k.wav            16 kHz 16-Bit Mono (Basis für Transkription & 5-ms-Pegel)
       schnitt/db10ms.npy            10-ms-Pegelkurve
       studio/ton/stimme_quelle.wav  48 kHz gemasterte Rohstimme (−14 LUFS linear=true) für den Live-Player!

  2. Fertige Schnitt-Tonspur aus timeline.json (oder schnitt.json) zusammenbauen:
     python3 ton_mastern.py --schnitt <projektordner>
     Erzeugt:
       schnitt/ton_schnitt.wav       48 kHz gemasterte Schnitt-Tonspur (6-ms-Rampen, Highpass, Kompressor, −14 LUFS)
"""
from __future__ import annotations
import argparse
import json
import os
import subprocess
import sys
import wave
import numpy as np


def loudnorm_zweistufig(eingang_wav: str, ausgang_wav: str, extra_filter: str = ''):
    """Wendet optional Highpass/Kompressor an und normalisiert danach zweistufig linear auf −14 LUFS."""
    tmp_roh = ausgang_wav + '.vor_norm.wav'
    try:
        if extra_filter:
            subprocess.run(
                ['ffmpeg', '-loglevel', 'error', '-y', '-i', eingang_wav, '-af', extra_filter, '-ar', '48000', '-ac', '1', '-c:a', 'pcm_s24le', tmp_roh],
                check=True,
            )
            mess_eingang = tmp_roh
        else:
            mess_eingang = eingang_wav

        r = subprocess.run(
            ['ffmpeg', '-hide_banner', '-i', mess_eingang, '-af', 'loudnorm=I=-14:TP=-1.5:LRA=11:print_format=json', '-f', 'null', '-'],
            capture_output=True, text=True, check=True,
        ).stderr
        m = json.loads(r[r.rindex('{'):r.rindex('}') + 1])
        ln = (
            f"loudnorm=I=-14:TP=-1.5:LRA=11:"
            f"measured_I={m['input_i']}:measured_TP={m['input_tp']}:"
            f"measured_LRA={m['input_lra']}:measured_thresh={m['input_thresh']}:"
            f"offset={m['target_offset']}:linear=true"
        )
        tmp_out = ausgang_wav + '.tmp.wav'
        subprocess.run(
            ['ffmpeg', '-loglevel', 'error', '-y', '-i', mess_eingang, '-af', ln, '-ar', '48000', '-ac', '1', '-c:a', 'pcm_s24le', tmp_out],
            check=True,
        )
        os.replace(tmp_out, ausgang_wav)
    finally:
        if os.path.exists(tmp_roh):
            try:
                os.remove(tmp_roh)
            except OSError:
                pass


def extrahiere_quelle(video_pfad: str, projekt: str):
    schnitt_dir = os.path.join(projekt, 'schnitt')
    ton_dir = os.path.join(projekt, 'studio', 'ton')
    os.makedirs(schnitt_dir, exist_ok=True)
    os.makedirs(ton_dir, exist_ok=True)

    ton48 = os.path.join(schnitt_dir, 'ton48k.wav')
    ton16 = os.path.join(schnitt_dir, 'ton16k.wav')
    db10 = os.path.join(schnitt_dir, 'db10ms.npy')
    stimme_quelle = os.path.join(ton_dir, 'stimme_quelle.wav')

    print('Ton extrahieren (48 kHz + 16 kHz) …')
    subprocess.run(
        ['ffmpeg', '-loglevel', 'error', '-y', '-i', video_pfad, '-vn', '-ac', '1', '-ar', '48000', '-c:a', 'pcm_s24le', ton48],
        check=True,
    )
    subprocess.run(
        ['ffmpeg', '-loglevel', 'error', '-y', '-i', ton48, '-ar', '16000', '-ac', '1', '-c:a', 'pcm_s16le', ton16],
        check=True,
    )

    with wave.open(ton16, 'rb') as w:
        x = np.frombuffer(w.readframes(w.getnframes()), dtype=np.int16).astype(np.float64) / 32768.0
    h = 160
    n = len(x) // h
    db = 10.0 * np.log10((x[:n * h].reshape(n, h) ** 2).mean(axis=1) + 1e-12)
    np.save(db10, db.astype(np.float32))

    print('Stimme mastern (Highpass 70 Hz, Kompressor, −14 LUFS linear) → studio/ton/stimme_quelle.wav …')
    loudnorm_zweistufig(
        ton48,
        stimme_quelle,
        extra_filter='highpass=f=70,acompressor=threshold=-20dB:ratio=2.5:attack=8:release=120',
    )
    print(f'✓ Ton bereit: {ton48}, {ton16}, {stimme_quelle}')


def baue_schnitt_ton(projekt: str):
    schnitt_dir = os.path.join(projekt, 'schnitt')
    ton48 = os.path.join(schnitt_dir, 'ton48k.wav')
    if not os.path.exists(ton48):
        sys.exit(f'Fehlt: {ton48}')

    tl_pfad = os.path.join(projekt, 'studio', 'timeline.json')
    sj_pfad = os.path.join(schnitt_dir, 'schnitt.json')
    if os.path.exists(tl_pfad):
        tl = json.load(open(tl_pfad, encoding='utf-8'))
        stuecke = tl['schnitt_stuecke']
        tempo = float(tl.get('tempo') or 1.0)
        key_a, key_b = 'ton_a', 'ton_b'
    elif os.path.exists(sj_pfad):
        sj = json.load(open(sj_pfad, encoding='utf-8'))
        stuecke = sj['stuecke']
        tempo = float(sj.get('tempo') or 1.0)
        key_a, key_b = 'src_a', 'src_b'
    else:
        sys.exit('Weder studio/timeline.json noch schnitt/schnitt.json gefunden.')

    sr, rampe_s = 48000, 0.006
    pcm = subprocess.run(
        ['ffmpeg', '-loglevel', 'error', '-i', ton48, '-f', 'f32le', '-ac', '1', '-ar', str(sr), '-'],
        capture_output=True, check=True,
    ).stdout
    x = np.frombuffer(pcm, dtype='<f4')
    nf = int(round(rampe_s * sr))
    rampe = np.arange(nf, dtype=np.float32) / max(1, nf)

    teile = []
    for s in stuecke:
        a = float(s.get(key_a) if s.get(key_a) is not None else s['src_a'])
        b = float(s.get(key_b) if s.get(key_b) is not None else s['src_b'])
        y = x[int(round(a * sr)):int(round(b * sr))].copy()
        if len(y) == 0:
            continue
        k = min(nf, len(y) // 2)
        if k > 0:
            y[:k] *= rampe[:k]
            y[len(y) - k:] *= rampe[:k][::-1]
        teile.append(y)

    if not teile:
        sys.exit('Keine Tonstücke zum Zusammensetzen gefunden.')

    ton_roh = os.path.join(schnitt_dir, 'ton_roh.wav')
    ton_schnitt = os.path.join(schnitt_dir, 'ton_schnitt.wav')
    af = (f'atempo={tempo:.4f},' if abs(tempo - 1.0) > 1e-4 else '') + 'highpass=f=70,acompressor=threshold=-20dB:ratio=2.5:attack=8:release=120'
    subprocess.run(
        ['ffmpeg', '-loglevel', 'error', '-y', '-f', 'f32le', '-ar', str(sr), '-ac', '1', '-i', '-', '-af', af, '-c:a', 'pcm_s24le', ton_roh],
        input=np.concatenate(teile).astype('<f4').tobytes(),
        check=True,
    )
    loudnorm_zweistufig(ton_roh, ton_schnitt)
    print(f'✓ Schnitt-Ton gemastert (−14 LUFS linear) → {ton_schnitt}')


if __name__ == '__main__':
    ap = argparse.ArgumentParser(description='Ton-Extraktion, Schnitt-Assembly & −14 LUFS Mastering')
    ap.add_argument('--quelle', help='Rohvideo zum Extrahieren & Mastern der Live-Stimmquelle')
    ap.add_argument('--projekt', help='Projektordner (für --quelle)')
    ap.add_argument('--schnitt', help='Projektordner für fertige ton_schnitt.wav aus timeline.json')
    args = ap.parse_args()

    if args.quelle:
        if not args.projekt:
            sys.exit('--quelle benötigt --projekt <ordner>')
        extrahiere_quelle(os.path.abspath(args.quelle), os.path.abspath(args.projekt))
    elif args.schnitt:
        baue_schnitt_ton(os.path.abspath(args.schnitt))
    else:
        ap.print_help()
        sys.exit(1)
