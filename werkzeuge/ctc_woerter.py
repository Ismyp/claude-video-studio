#!/usr/bin/env python3
"""Optionales 20-ms Wort-Alignment mit wav2vec2-CTC (ohne Sprachmodell → jede Wiederholung, jeder Abbruch bleibt erhalten).

Voraussetzung (optional über ./setup.sh --mit-ctc): torch + transformers.
Aufruf:
  python3 ctc_woerter.py <projektordner>
Liest <projekt>/schnitt/ton16k.wav + phrasen_text.json und aktualisiert <projekt>/schnitt/ctc_woerter.json.
"""
from __future__ import annotations
import json
import os
import sys
import time
import wave
import numpy as np

MOD = 'jonatasgrosman/wav2vec2-large-xlsr-53-german'


def main():
    if len(sys.argv) < 2:
        sys.exit('Aufruf: python3 ctc_woerter.py <projektordner>')

    try:
        import torch
        from transformers import Wav2Vec2ForCTC, Wav2Vec2Processor
    except ImportError:
        sys.exit('torch/transformers nicht installiert. Optional mit `./setup.sh --mit-ctc` nachinstallieren.')

    projekt = os.path.abspath(sys.argv[1])
    schnitt = os.path.join(projekt, 'schnitt')
    ton16 = os.path.join(schnitt, 'ton16k.wav')
    ph_pfad = os.path.join(schnitt, 'phrasen_text.json')
    if not os.path.exists(ton16) or not os.path.exists(ph_pfad):
        sys.exit(f'Fehlt: {ton16} oder {ph_pfad}')

    proc = Wav2Vec2Processor.from_pretrained(MOD)
    model = Wav2Vec2ForCTC.from_pretrained(MOD).eval()
    dev = 'mps' if torch.backends.mps.is_available() else 'cpu'
    model.to(dev)

    with wave.open(ton16, 'rb') as w:
        X = np.frombuffer(w.readframes(w.getnframes()), dtype=np.int16).astype(np.float32) / 32768.0
    step = model.config.inputs_to_logits_ratio / 16000.0

    def erkennen(a: float, b: float):
        x = X[int(a * 16000):int(b * 16000)]
        if len(x) < 4000:
            x = np.pad(x, (0, 4000 - len(x)))
        inp = proc(x, sampling_rate=16000, return_tensors='pt')
        with torch.no_grad():
            lg = model(inp.input_values.to(dev)).logits[0].cpu()
        ids = torch.argmax(lg, -1)
        out = proc.tokenizer.decode(ids, output_word_offsets=True)
        return [[round(a + o['start_offset'] * step, 3), round(a + o['end_offset'] * step, 3), o['word']] for o in out.word_offsets]

    P = json.load(open(ph_pfad, encoding='utf-8'))
    erg = {}
    t0 = time.time()
    for k, p in enumerate(P):
        erg[str(k)] = erkennen(max(0.0, float(p['a']) - 0.05), float(p['b']) + 0.05)

    out_pfad = os.path.join(schnitt, 'ctc_woerter.json')
    json.dump(erg, open(out_pfad, 'w', encoding='utf-8'), ensure_ascii=False)
    print(f'✓ CTC-Alignment: {len(P)} Phrasen in {time.time() - t0:.1f} s ({dev}) → {out_pfad}')


if __name__ == '__main__':
    main()
