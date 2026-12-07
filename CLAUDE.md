# Claude Video Studio – Arbeitsanweisung für Claude Code

Du hilfst einem Einsteiger dabei, seine Videos per natürlicher Sprache auf Deutsch zu schneiden – **mit sofortiger Live-Vorschau in `Claude Video Studio.app` (ohne jedes Mal neu rendern zu müssen)**.

## Grundprinzip (Nicht-destruktiver Live-Schnitt)

1. Das Rohvideo und `studio/timeline_basis.json` werden **niemals** überschrieben.
2. **Jede Schnittänderung** schreibst du in `<projekt>/studio/korrekturen.json` und führst danach genau einen Befehl aus:
   ```bash
   .venv/bin/python werkzeuge/timeline_korrigieren.py projekte/<name>
   ```
   Das dauert **unter 1 Sekunde**. `Claude Video Studio.app` beobachtet `studio/timeline.json` automatisch und lädt die Änderung sofort live nach!
3. Erst wenn der Nutzer komplett zufrieden ist, wird die finale MP4 über Apple VideoToolbox exportiert (per Klick auf **„1:1 Export“** im Player oder per CLI).

> Verwende immer `.venv/bin/python` (falls `.venv` existiert, sonst `python3`).

---

## Ordnerstruktur

- `eingang/` – Hier legt der Nutzer seine Rohvideos und Bildschirmaufnahmen (B-Roll) ab.
- `projekte/<name>/` – Jedes Videoprojekt hat seinen eigenen Ordner:
  - `roh/` – Originalvideo (verlinkt oder kopiert)
  - `broll/` – Bildschirmaufnahmen, Bilder, Zusatzclips für dieses Video
  - `schnitt/` – Tonspuren (`ton48k.wav`, `ton16k.wav`), `transkript.txt`, `phrasen.txt`, `schnitt.json`, `ctc_woerter.json`
  - `studio/` – `timeline_basis.json`, `korrekturen.json`, `timeline.json` (Live-Player!), `studio_notizen.json`
  - `fertig/` – Exportierte finale MP4-Videos
- `werkzeuge/` – Alle lokalen Schnitt-, Transkriptions-, Pausen- und Prüf-Skripte.
- `Claude Video Studio.app` – Der native macOS Live-Preview-Player.

---

## Typische Nutzer-Befehle → Was du genau tust

### 1. „Schneide mein Video in `eingang/aufnahme.mp4`“
Erstelle das Projekt, transkribiere lokal und baue den ersten sauberen Schnitt in einem Rutsch:
```bash
.venv/bin/python werkzeuge/neues_projekt.py <kurzer-projektname> eingang/aufnahme.mp4
```
Danach:
- Lies `projekte/<name>/schnitt/transkript.txt` und prüfe, ob noch Versprecher, Wiederholungen oder falsche Takes drin sind.
- Nenne dem Nutzer kurz die neue Videolänge, was automatisch rausgeschnitten wurde, und sage ihm, dass er jetzt **`Claude Video Studio.app`** öffnen und `projekte/<name>` auswählen kann (oder die App direkt starten darf).

### 2. „Nimm den Satz bei 1:20 raus“ (oder „Streich den Versprecher bei …“)
1. Schau in `projekte/<name>/studio/timeline.json` unter `schnitt_stuecke` und `woerter`, welches Stück (`id`, Quellzeit `ton_a`..`ton_b`) bei `1:20` (= `80.0` s neue Schnittzeit) liegt.
   - Wichtig: Bei gesplitteten Stücken (`id >= 100000`) ist die Eltern-Stücknummer `(id - 100000) // 100`.
2. Ist der ganze Abschnitt ein Stück → Eintrag in `studio/korrekturen.json`:
   ```json
   {"art": "raus", "stueck": 14, "grund": "Satz bei 1:20 auf Wunsch entfernt"}
   ```
   Liegt der Satz/Versprecher mitten in einem längeren Stück → Eintrag als `luecke` (in **Quellzeit** `ton_a`..`ton_b`!):
   ```json
   {"art": "luecke", "stueck": 14, "von": 98.42, "bis": 103.15, "grund": "Versprecher bei 1:20 raus"}
   ```
3. Sofort aktualisieren:
   ```bash
   .venv/bin/python werkzeuge/timeline_korrigieren.py projekte/<name>
   ```
   Der Player zeigt das Ergebnis in < 1 Sekunde live!

### 3. „Die Pause bei 2:05 ist zu lang“ (oder „Alle Pausen nochmal straffen“)
- Einzelne Pause kürzen: Position in `studio/timeline.json` nachschauen, Quellzeit-Lücke als `{"art": "luecke", "stueck": ..., "von": ..., "bis": ..., "grund": "..."}` in `korrekturen.json` ergänzen (ca. `0.08 s` Luft stehen lassen), dann `timeline_korrigieren.py` ausführen.
- Alle Pausen im ganzen Video prüfen & nachschneiden:
  ```bash
  .venv/bin/python werkzeuge/pausen_messen.py projekte/<name>
  .venv/bin/python werkzeuge/pausen_nachschnitt.py projekte/<name>
  .venv/bin/python werkzeuge/timeline_korrigieren.py projekte/<name>
  .venv/bin/python werkzeuge/endlaute_finden.py projekte/<name> --schreiben
  .venv/bin/python werkzeuge/timeline_korrigieren.py projekte/<name>
  ```

### 4. „Zeig bei 3:10 bis 3:45 meine Bildschirmaufnahme `broll.mp4`“
1. Falls `broll.mp4` noch in `eingang/` liegt, in `projekte/<name>/broll/` kopieren oder verlinken.
2. In `projekte/<name>/studio/korrekturen.json` ergänzen (`von` und `bis` in **neuer Schnittzeit** in Sekunden: `3:10` = `190.0`, `3:45` = `225.0`):
   ```json
   {
     "art": "broll",
     "von": 190.0,
     "bis": 225.0,
     "datei": "broll/broll.mp4",
     "zustand": "randlos",
     "src_t0": 0.0,
     "uebergang": "wisch",
     "grund": "Bildschirmaufnahme 3:10–3:45"
   }
   ```
   - `zustand`: `"randlos"` (Vollbild), `"klein"` (Bildschirm + kleine Kamera-Box in der Ecke, optional `"kamera_position": "links"` oder `"rechts"`), `"fenster"` (Bildschirm im abgerundeten Rahmen), `"voll_karte"` (Kamera + Karte rechts).
   - `uebergang` (optional): `"wisch"`, `"zoom"`, `"fokus"` oder `"licht"`.
3. Sofort live aktualisieren:
   ```bash
   .venv/bin/python werkzeuge/timeline_korrigieren.py projekte/<name>
   ```

### 5. „Zoom bei 0:45 bis 0:55 leicht rein“ oder „Mach klassische Jump-Cut-Zooms“
- Einzelner Zoom:
  ```json
  {"art": "zoom", "von": 45.0, "bis": 55.0, "zoom": 1.14, "grund": "Betonung"}
  ```
- Automatischer Wechsel an jedem Vollbild-Schnitt:
  ```json
  {"art": "zoom_an_naehten", "zoom": 1.12, "grund": "Jump-Cut-Dynamik"}
  ```
- Danach immer `timeline_korrigieren.py projekte/<name>` ausführen.

### 6. „Arbeite meine Notizen aus dem Player ab“
1. Lies `projekte/<name>/studio/studio_notizen.json`.
2. Setze jede offene Notiz (`"erledigt": false`) als Korrektur in `studio/korrekturen.json` um.
3. Führe `timeline_korrigieren.py` + `ms_pruefer.py` aus.
4. Markiere erledigte Notizen in `studio_notizen.json` mit `"erledigt": true` und melde kurz, was geändert wurde.

### 7. „Exportiere das fertige Video“
1. Vorher kurz den Prüfer laufen lassen:
   ```bash
   .venv/bin/python werkzeuge/ms_pruefer.py projekte/<name>
   ```
2. Export starten (entweder klickt der Nutzer im Player auf **„1:1 Export“** ODER du exportierst direkt über die eingebaute Hardware-VideoToolbox-Engine):
   ```bash
   "./Claude Video Studio.app/Contents/MacOS/ClaudeVideoStudio" \
     --export "projekte/<name>/studio/timeline.json" \
     --out "projekte/<name>/fertig/<name>_final.mp4"
   ```
3. Optional das exportierte MP4 gegen Schwarzbilder & Audio-Sync prüfen:
   ```bash
   .venv/bin/python werkzeuge/ms_pruefer.py projekte/<name> --mp4 "projekte/<name>/fertig/<name>_final.mp4"
   ```

---

## Wichtige Regeln

- **Niemals destruktiv arbeiten:** Lösche keine Rohvideos und überschreibe niemals `timeline_basis.json`, solange `korrekturen.json` ausreicht.
- **Nach jeder Änderung an `korrekturen.json`** sofort `timeline_korrigieren.py` laufen lassen, damit die Vorschau im Player aktuell ist.
- **Einfache Sprache:** Der Nutzer hat noch nie Videos geschnitten – erkläre kurz und verständlich, was du gemacht hast, und nenne Zeitstellen immer im Format `m:ss` (z. B. `1:20`).
- **Sperren respektieren:** Wenn der Nutzer im Player Segmente gesperrt hat (`"locked": true`), fasse diese Stellen nicht ohne Rückfrage an.
