#!/bin/bash
# Builds BoltType.app (früher „Murmel“; Bundle-ID bleibt com.jojuworld.murmel, damit Freigaben, Keys und Einstellungen erhalten bleiben), signs it with the Apple Development identity (stable, so macOS keeps the
# microphone/accessibility permissions across rebuilds). "./scripts/build.sh install" installs to /Applications.
set -euo pipefail
cd "$(dirname "$0")/.."

# BOLTTYPE_UNIVERSAL=1 baut für Apple Silicon + Intel in einem (für Weitergabe/Release).
if [ "${BOLTTYPE_UNIVERSAL:-0}" = "1" ]; then
  swift build -c release --arch arm64 --arch x86_64
  BIN=.build/apple/Products/Release
else
  swift build -c release
  BIN=.build/release
fi
APP=build/BoltType.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN/Murmel" "$APP/Contents/MacOS/BoltType"
cp "$BIN/murmel-mcp" "$APP/Contents/MacOS/bolttype-mcp"
cp Resources/Info.plist "$APP/Contents/Info.plist"

if [ ! -f Resources/AppIcon.icns ]; then
  TMP=$(mktemp -d)
  swift scripts/make-icon.swift "$TMP/icon.png"
  mkdir "$TMP/AppIcon.iconset"
  for s in 16 32 128 256 512; do
    sips -z $s $s "$TMP/icon.png" --out "$TMP/AppIcon.iconset/icon_${s}x${s}.png" >/dev/null
    sips -z $((s*2)) $((s*2)) "$TMP/icon.png" --out "$TMP/AppIcon.iconset/icon_${s}x${s}@2x.png" >/dev/null
  done
  iconutil -c icns "$TMP/AppIcon.iconset" -o Resources/AppIcon.icns
  rm -rf "$TMP"
fi
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

# Eigenes Zertifikat, falls vorhanden (Freigaben bleiben über Neubauten erhalten), sonst Ad-hoc-Signatur
# („-“) – so kann jeder ohne Apple-Konto bauen. BOLTTYPE_SIGN_IDENTITY überschreibt beides.
IDENTITY="${BOLTTYPE_SIGN_IDENTITY:-${MURMEL_SIGN_IDENTITY:-}}"
if [ -z "$IDENTITY" ]; then
  if security find-identity -v -p codesigning 2>/dev/null | grep -q "Apple Development"; then
    IDENTITY="Apple Development"
  else
    IDENTITY="-"
  fi
fi
echo "Signatur: $IDENTITY"
codesign --force --sign "$IDENTITY" --timestamp=none --identifier com.jojuworld.murmel.mcp "$APP/Contents/MacOS/bolttype-mcp"
codesign --force --sign "$IDENTITY" --timestamp=none --identifier com.jojuworld.murmel "$APP"
codesign --verify --strict "$APP"
echo "Gebaut: $APP"

if [ "${1:-}" = "install" ]; then
  pkill -x Murmel 2>/dev/null || true
  pkill -x BoltType 2>/dev/null || true
  pkill -x Riffex 2>/dev/null || true
  sleep 0.5
  rm -rf /Applications/Murmel.app /Applications/Riffex.app /Applications/BoltType.app
  cp -R "$APP" /Applications/BoltType.app
  open /Applications/BoltType.app
  echo "Installiert: /Applications/BoltType.app"
fi
