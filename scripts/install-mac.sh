#!/bin/bash
# Riffex aus dem Quellcode bauen und installieren (für alle, die das Repo geklont haben).
# Braucht nur die Xcode Command Line Tools (xcode-select --install), kein Apple-Konto.
#   ./scripts/install-mac.sh            → bauen + nach /Applications (oder ~/Applications) installieren
#   ./scripts/install-mac.sh --mcp      → zusätzlich in Claude Code als MCP-Server eintragen
set -euo pipefail
cd "$(dirname "$0")/.."

if ! command -v swift >/dev/null 2>&1; then
  echo "Swift fehlt. Bitte zuerst die Xcode Command Line Tools installieren:  xcode-select --install" >&2
  exit 1
fi
if [ "$(sw_vers -productVersion | cut -d. -f1)" -lt 14 ]; then
  echo "Riffex braucht macOS 14 (Sonoma) oder neuer." >&2
  exit 1
fi

./scripts/build.sh

DEST=/Applications
if [ ! -w "$DEST" ]; then DEST="$HOME/Applications"; mkdir -p "$DEST"; fi
pkill -x Riffex 2>/dev/null || true
sleep 0.5
rm -rf "$DEST/Riffex.app"
cp -R build/Riffex.app "$DEST/Riffex.app"
echo "Installiert: $DEST/Riffex.app"

if [ "${1:-}" = "--mcp" ]; then
  if command -v claude >/dev/null 2>&1; then
    claude mcp remove --scope user riffex >/dev/null 2>&1 || true
    claude mcp add --scope user riffex -- "$DEST/Riffex.app/Contents/MacOS/riffex-mcp"
    echo "In Claude Code eingetragen (Werkzeug: mcp__riffex__ask_user_dictation)."
  else
    echo "Hinweis: 'claude' nicht gefunden – MCP-Eintrag übersprungen." >&2
  fi
fi

open "$DEST/Riffex.app"
echo "Fertig. Beim ersten Start fragt macOS nach Mikrofon und Bedienungshilfen."
