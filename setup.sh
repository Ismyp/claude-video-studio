#!/usr/bin/env bash
set -euo pipefail

# Einmal-Einrichtung für Claude Video Studio (macOS Apple Silicon)
# Nutzung:
#   ./setup.sh              Standard-Installation (schnell, inkl. mlx-whisper)
#   ./setup.sh --mit-ctc    Zusätzlich optionales 20-ms CTC-Wort-Alignment (torch + transformers)
#   ./setup.sh --rebuild    Claude Video Studio.app neu aus dem Quellcode bauen

DIR="$(cd "$(dirname "$0")" && pwd)"
cd "$DIR"

MIT_CTC=0
REBUILD=0
for arg in "$@"; do
  case "$arg" in
    --mit-ctc) MIT_CTC=1 ;;
    --rebuild) REBUILD=1 ;;
    -h|--help)
      echo "Nutzung: ./setup.sh [--mit-ctc] [--rebuild]"
      exit 0
      ;;
  esac
done

echo "======================================================"
echo "  Claude Video Studio – Einrichtung (macOS)"
echo "======================================================"

ARCH="$(uname -m)"
if [ "$ARCH" != "arm64" ]; then
  echo "Hinweis: Erkannte Architektur ist '$ARCH' (optimiert für Apple Silicon arm64)."
fi

# 1. Homebrew prüfen
if ! command -v brew >/dev/null 2>&1; then
  echo "✗ Homebrew ist noch nicht installiert."
  echo "  Installiere es mit:"
  echo '  /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"'
  echo "  und starte danach ./setup.sh erneut."
  exit 1
fi
echo "✓ Homebrew gefunden: $(command -v brew)"

# 2. ffmpeg / ffprobe prüfen (bei Bedarf installieren)
if ! command -v ffmpeg >/dev/null 2>&1 || ! command -v ffprobe >/dev/null 2>&1; then
  echo "→ Installiere ffmpeg über Homebrew …"
  brew install ffmpeg
fi
echo "✓ ffmpeg gefunden: $(ffmpeg -version | head -n 1)"

# 3. Python 3 prüfen
PYTHON_BIN="$(command -v python3 || true)"
if [ -z "$PYTHON_BIN" ]; then
  echo "→ Installiere python3 über Homebrew …"
  brew install python
  PYTHON_BIN="$(command -v python3)"
fi
echo "✓ Python gefunden: $($PYTHON_BIN --version)"

# 4. Lokale virtuelle Umgebung (.venv) erstellen & Pakete installieren
if [ ! -d "$DIR/.venv" ]; then
  echo "→ Erstelle lokale Python-Umgebung (.venv) …"
  "$PYTHON_BIN" -m venv "$DIR/.venv"
fi

VENV_PY="$DIR/.venv/bin/python"
VENV_PIP="$DIR/.venv/bin/pip"

echo "→ Aktualisiere pip & installiere Kernpakete (numpy) …"
"$VENV_PIP" install --quiet --upgrade pip
"$VENV_PIP" install --quiet numpy

if [ "$ARCH" = "arm64" ]; then
  echo "→ Installiere mlx-whisper (lokale Apple-Silicon-Transkription) …"
  if ! "$VENV_PIP" install --quiet mlx-whisper; then
    echo "Hinweis: mlx-whisper konnte nicht installiert werden – installiere faster-whisper als Fallback …"
    "$VENV_PIP" install --quiet faster-whisper
  fi
else
  echo "→ Installiere faster-whisper (lokale Transkription) …"
  "$VENV_PIP" install --quiet faster-whisper
fi

if [ "$MIT_CTC" -eq 1 ]; then
  echo "→ Installiere optionales 20-ms CTC-Alignment (torch + transformers) …"
  "$VENV_PIP" install --quiet torch transformers
fi

# 5. Claude Video Studio.app prüfen / bei Bedarf bauen
APP="$DIR/Claude Video Studio.app"
if [ "$REBUILD" -eq 1 ] || [ ! -x "$APP/Contents/MacOS/ClaudeVideoStudio" ]; then
  if ! command -v swift >/dev/null 2>&1; then
    echo "✗ Swift Compiler nicht gefunden. Bitte einmalig 'xcode-select --install' ausführen."
    exit 1
  fi
  echo "→ Baue Claude Video Studio.app …"
  "$DIR/player/build_app.sh"
else
  echo "✓ Claude Video Studio.app ist startbereit: $APP"
fi

# 6. Quarantäne-Attribut nach Download entfernen (damit macOS die App ohne Warnung öffnet)
if [ -d "$APP" ]; then
  xattr -dr com.apple.quarantine "$APP" 2>/dev/null || true
fi

# 7. Basis-Ordner sicherstellen
mkdir -p "$DIR/eingang" "$DIR/projekte"

echo ""
echo "======================================================"
echo "  ✓ Alles eingerichtet!"
echo "======================================================"
echo "Nächste Schritte:"
echo "  1. Lege dein Rohvideo in den Ordner 'eingang/'."
echo "  2. Starte hier im Ordner Claude Code ('claude') und sag:"
echo "     \"Schneide mein Video in eingang/mein_video.mp4\""
echo "  3. Öffne 'Claude Video Studio.app' für die sofortige Live-Vorschau!"
