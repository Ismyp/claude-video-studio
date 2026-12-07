# Claude Video Studio – Videos schneiden per Chat (ohne Neurendern)

Willkommen! Mit diesem Paket schneidest du deine Videos einfach dadurch, dass du **Claude Code auf Deutsch sagst, was du willst** – und siehst jede Änderung **sofort live** in der Mac-App **`Claude Video Studio.app`**, ohne jedes Mal minutenlang neu rendern zu müssen.

Du brauchst **keine Vorkenntnisse** im Videoschnitt. Alles läuft lokal auf deinem Mac (Apple Silicon, ab macOS 14).

---

## In 3 Schritten zum fertigen Video

### Schritt 1: Einmalig einrichten (dauert ca. 1–2 Minuten)

Öffne das **Terminal** in diesem Ordner und führe einmalig aus:

```bash
./setup.sh
```

Das Skript prüft `ffmpeg` und Python, richtet eine saubere lokale Python-Umgebung (`.venv`) für die automatische Spracherkennung ein und macht `Claude Video Studio.app` startbereit.

### Schritt 2: Video reinlegen & Claude schneiden lassen

1. Kopiere dein Rohvideo (z. B. `aufnahme.mp4` oder `.mov`) in den Ordner **`eingang/`**.
2. Starte in diesem Ordner **Claude Code** (`claude`) und schreib einfach:

> *„Schneide mein Video in `eingang/aufnahme.mp4`“*

Claude erledigt automatisch:
- Tonspur extrahieren und auf angenehme YouTube-Lautstärke (**−14 LUFS**) bringen
- Komplettes Video lokal transkribieren (mit genauen Wort-Zeitstempeln)
- Lange Pausen, Atemgeräusche und offensichtliche Doppel-Takes sauber herausschneiden
- Eine fertige Live-Timeline erstellen

### Schritt 3: Live anschauen, anpassen & exportieren

1. Öffne **`Claude Video Studio.app`** per Doppelklick und klicke auf **„Projekt öffnen …“** (wähle deinen Ordner in `projekte/` – oder ziehe ihn einfach ins Fenster!).
2. Schau dir den Schnitt live an. Wenn du etwas ändern willst, sag es einfach Claude – **du musst die App nicht schließen**: Sobald Claude fertig ist (dauert unter 1 Sekunde!), lädt der Player deine Änderung **automatisch live nach**.
3. Wenn alles passt, klicke oben rechts auf den grünen Knopf **„1:1 Export“**. Dein fertiges MP4 landet in `projekte/<name>/fertig/` **und** automatisch in deinem `Downloads`-Ordner.

---

## Beispiel-Befehle für Claude

Du kannst ganz normal auf Deutsch mit Claude sprechen:

- **Neues Video starten:**
  *„Schneide mein Video in `eingang/aufnahme.mp4`“*
- **Satz oder Versprecher entfernen:**
  *„Nimm den Satz bei 1:20 raus“*
  *„Bei 0:42 hab ich mich versprochen, schneid das raus“*
- **Pausen straffen:**
  *„Die Pause bei 2:05 ist noch zu lang“*
  *„Straffe bitte alle Pausen im ganzen Video nochmal“*
- **Bildschirmaufnahme oder B-Roll einblenden:**
  *„Zeig bei 3:10 bis 3:45 meine Bildschirmaufnahme `eingang/screen.mp4` im Vollbild“*
  *„Zeig bei 4:00 bis 4:20 `eingang/demo.mp4` und lass mich klein unten rechts im Bild“*
- **Kamera-Zoom für mehr Dynamik:**
  *„Zoom bei 0:30 bis 0:40 leicht rein“*
  *„Mach leichte Jump-Cut-Zooms an den Schnitten“*
- **Deine Player-Notizen abarbeiten:**
  *„Arbeite meine Notizen aus dem Player ab“*
- **Fertigstellen:**
  *„Exportiere das fertige Video“*

---

## Tasten im Live-Player (`Claude Video Studio.app`)

| Taste | Funktion |
|---|---|
| **Leertaste** | Abspielen / Pause |
| **← / →** | 1 Einzelbild zurück / vor |
| **⇧← / ⇧→** | Zum vorherigen / nächsten Satz springen |
| **N** | Korrektur-Notiz exakt an dieser Millisekunde für Claude speichern |
| **⌘O** | Projektordner oder `timeline.json` öffnen |
| **⌘R** | Timeline manuell neu laden (passiert sonst automatisch) |

**Tipp:** Rechts im Tab **„Transkript“** kannst du nach beliebigen Wörtern suchen und jeden Satz einfach anklicken, um direkt dorthin zu springen!

---

## Kurze FAQ

**Brauche ich bezahlte API-Keys?**
Nein! Die Spracherkennung (Whisper), die 5-ms-Pausen- und Kantenanalyse, der Live-Player und der schnelle Hardware-Export laufen zu **100 % lokal** auf deinem Mac.

**Wird mein Originalvideo verändert?**
Nein, niemals. Alle Schnitte sind nicht-destruktiv in `studio/korrekturen.json` gespeichert. Du kannst jede Änderung jederzeit rückgängig machen.

**macOS zeigt beim ersten Start „App kann nicht geöffnet werden“?**
Führe einmal `./setup.sh` aus – das entfernt das Download-Flag automatisch. Alternativ: Rechtsklick auf `Claude Video Studio.app` → **Öffnen**.

**Wie schnell ist der Export?**
Dank Apple VideoToolbox (Hardware-Encoder) exportiert die App ein 10-Minuten-Video in Full HD meist in unter 1–2 Minuten – exakt 1:1 so, wie du es in der Vorschau gesehen hast.

**Kann ich die Player-App selbst neu bauen?**
Ja, der komplette Swift-Quellcode liegt in `player/`. Einfach `./setup.sh --rebuild` oder `./player/build_app.sh` ausführen.
