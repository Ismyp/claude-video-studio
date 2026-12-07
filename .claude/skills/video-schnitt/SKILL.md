---
name: video-schnitt
description: Führt den kompletten klassischen Videoschnitt-Workflow mit Live-Vorschau in Claude Video Studio durch – vom Rohvideo über lokale Transkription, automatischen Roh- und 5-ms-Feinschnitt bis zu Korrektur-Schleifen (Sätze streichen, Pausen kürzen, Zooms, B-Roll/Bildschirm einblenden) und 1:1 Hardware-MP4-Export. Nutze diesen Skill immer, wenn ein Video geschnitten, gekürzt, mit B-Roll versehen, geprüft oder exportiert werden soll.
---

# Video-Schnitt-Workflow (Claude Video Studio)

Du begleitest den Nutzer Schritt für Schritt – verständlich, schnell und **ohne unnötiges Neurendern**, weil jede Änderung über `studio/korrekturen.json` → `timeline_korrigieren.py` in unter 1 Sekunde live in `Claude Video Studio.app` erscheint.

Verwende immer `.venv/bin/python` (Fallback: `python3`).

## Phase 1 – Import, Transkript & Erster Schnitt

Wenn ein neues Rohvideo vorliegt (z. B. `eingang/aufnahme.mp4`):

```bash
.venv/bin/python werkzeuge/neues_projekt.py <projektname> <pfad/zum/video.mp4>
```

Das erledigt automatisch:
1. Projektordner `projekte/<projektname>/` anlegen (`roh/`, `schnitt/`, `studio/ton/`, `broll/`, `fertig/`)
2. Ton extrahieren (48 kHz + 16 kHz) und Live-Stimmquelle auf **−14 LUFS linear** mastern
3. Lokal auf Apple Silicon transkribieren (`mlx-whisper` / `faster-whisper`) mit Wort-Zeitstempeln
4. Automatischen Rohschnitt bauen (Stille, Rauschen, Halluzinationen, offensichtliche Doppel-Takes raus)
5. 5-ms-Wortkanten (`kanten_alle.py`), Pausen in Stücken (`pausen_in_stuecken.py`) und abgeschnittene Endlaute (`endlaute_finden.py`) automatisch bereinigen
6. `studio/timeline.json` erzeugen und mit `ms_pruefer.py` prüfen

Anschließend:
- Lies `projekte/<projektname>/schnitt/transkript.txt` kurz quer und weise auf eventuell noch vorhandene Versprecher oder lange Wiederholungen hin.
- Melde dem Nutzer die gekürzte Länge und sag ihm, dass er jetzt `Claude Video Studio.app` öffnen und `projekte/<projektname>` laden kann.

## Phase 2 – Feinschnitt & Korrektur-Schleife im Live-Player

Alle Wünsche des Nutzers (oder offene Einträge in `studio/studio_notizen.json`) werden **nicht-destruktiv** in `projekte/<projektname>/studio/korrekturen.json` eingetragen:

| Wunsch | Eintrag in `korrekturen.json` | Zeitbasis |
|---|---|---|
| Ganzes Stück / Satz raus | `{"art": "raus", "stueck": 12, "grund": "..."}` | Stück-ID aus `timeline_basis.json` |
| Versprecher / Pause mitten im Stück raus | `{"art": "luecke", "stueck": 12, "von": 84.20, "bis": 87.65, "grund": "..."}` | **Quellzeit** (`ton_a`..`ton_b`) |
| Schnittkante fein verschieben | `{"art": "kante", "stueck": 12, "ton_a": 81.10, "ton_b": 89.40, "grund": "..."}` | **Quellzeit** |
| Bildschirmaufnahme / B-Roll / Bild zeigen | `{"art": "broll", "von": 190.0, "bis": 225.0, "datei": "broll/screen.mp4", "zustand": "randlos", "src_t0": 0.0, "uebergang": "wisch", "grund": "..."}` | **Neue Schnittzeit** |
| Bild-in-Bild (Bildschirm + Kamera-Box) | wie `broll`, mit `"zustand": "klein"` und optional `"kamera_position": "links"` oder `"rechts"` | **Neue Schnittzeit** |
| Einzelner Kamera-Zoom | `{"art": "zoom", "von": 24.0, "bis": 31.0, "zoom": 1.14, "grund": "..."}` | **Neue Schnittzeit** |
| Jump-Cut-Zooms an allen Vollbild-Schnitten | `{"art": "zoom_an_naehten", "zoom": 1.12, "grund": "..."}` | automatisch |
| Kapitelmarke setzen | `{"art": "kapitel", "t0": 60.0, "titel": "Einrichtung", "grund": "..."}` | **Neue Schnittzeit** |

Nach jeder Änderung an `korrekturen.json`:
```bash
.venv/bin/python werkzeuge/timeline_korrigieren.py projekte/<projektname>
```
→ `Claude Video Studio.app` lädt die neue `timeline.json` binnen 1 Sekunde automatisch nach!

### Pausen-Nachkontrolle (bei Bedarf)
```bash
.venv/bin/python werkzeuge/pausen_messen.py projekte/<projektname>
.venv/bin/python werkzeuge/pausen_nachschnitt.py projekte/<projektname>
.venv/bin/python werkzeuge/timeline_korrigieren.py projekte/<projektname>
.venv/bin/python werkzeuge/endlaute_finden.py projekte/<projektname> --schreiben
.venv/bin/python werkzeuge/timeline_korrigieren.py projekte/<projektname>
```

### Wichtige Zuordnung bei gesplitteten Stücken
Wenn ein Stück bereits durch eine `luecke` geteilt wurde, trägt ein Teilstück in `timeline.json["schnitt_stuecke"]` eine ID `>= 100000`. Die zugehörige Eltern-Stücknummer für `korrekturen.json` ist:
`eltern_stueck = (id - 100000) // 100`.

## Phase 3 – Qualitätsprüfung & 1:1 Hardware-Export

1. Prüfer laufen lassen:
   ```bash
   .venv/bin/python werkzeuge/ms_pruefer.py projekte/<projektname>
   ```
2. Export starten (der Nutzer kann im Player auf den grünen **„1:1 Export“**-Knopf drücken, oder du exportierst per CLI):
   ```bash
   "./Claude Video Studio.app/Contents/MacOS/ClaudeVideoStudio" \
     --export "projekte/<projektname>/studio/timeline.json" \
     --out "projekte/<projektname>/fertig/<projektname>_final.mp4"
   ```
3. Fertiges MP4 kurz gegen Schwarzbilder & Ton-Synchronität prüfen:
   ```bash
   .venv/bin/python werkzeuge/ms_pruefer.py projekte/<projektname> --mp4 "projekte/<projektname>/fertig/<projektname>_final.mp4"
   ```
4. Dem Nutzer den Pfad zur fertigen MP4-Datei klar nennen.
