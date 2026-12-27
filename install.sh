#!/bin/bash
# Orbinkle für macOS installieren oder aktualisieren:
#   curl -fsSL https://raw.githubusercontent.com/gmn9t7pf7b-bit/bolttype/main/install.sh | bash
# Lädt die aktuelle Version, prüft SHA-256 und Signatur, kopiert die App nach „Programme“ und startet sie.
set -euo pipefail

main() {
  local base="https://github.com/gmn9t7pf7b-bit/bolttype/releases/latest/download"
  local dmg="Orbinkle-macOS.dmg" want have dest
  [ "$(uname -s)" = "Darwin" ] || { echo "Dieses Skript ist für macOS."; exit 1; }
  [ "$(sw_vers -productVersion | cut -d. -f1)" -ge 14 ] || { echo "Orbinkle braucht macOS 14 oder neuer."; exit 1; }

  TMP=$(mktemp -d)
  MNT="$TMP/mnt"
  trap 'hdiutil detach "$MNT" -quiet >/dev/null 2>&1 || true; rm -rf "$TMP"' EXIT

  echo "Lade Orbinkle …"
  curl -fL --proto '=https' --proto-redir '=https' --progress-bar -o "$TMP/$dmg" "$base/$dmg"
  curl -fsSL --proto '=https' --proto-redir '=https' -o "$TMP/sums" "$base/SHA256SUMS.txt"
  want=$(awk -v f="$dmg" '$2 == f { print $1 }' "$TMP/sums")
  have=$(shasum -a 256 "$TMP/$dmg" | awk '{ print $1 }')
  [ -n "$want" ] && [ "$want" = "$have" ] || { echo "Prüfsumme stimmt nicht – abgebrochen."; exit 1; }

  mkdir "$MNT"
  hdiutil attach "$TMP/$dmg" -nobrowse -readonly -quiet -mountpoint "$MNT"
  codesign --verify --deep --strict "$MNT/Orbinkle.app"
  [ "$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$MNT/Orbinkle.app/Contents/Info.plist")" = "com.jojuworld.murmel" ] \
    || { echo "Unerwartete App im Paket – abgebrochen."; exit 1; }

  dest="${ORBINKLE_DEST:-/Applications}"
  [ -w "$dest" ] || { dest="$HOME/Applications"; mkdir -p "$dest"; }
  # Erst vollständig kopieren, dann tauschen – so bleibt bei einem Fehler die alte Version erhalten.
  rm -rf "$dest/.Orbinkle.neu.app"
  ditto "$MNT/Orbinkle.app" "$dest/.Orbinkle.neu.app"
  if [ -z "${ORBINKLE_NO_START:-}" ]; then
    osascript -e 'if application id "com.jojuworld.murmel" is running then tell application id "com.jojuworld.murmel" to quit' >/dev/null 2>&1 || true
  fi
  rm -rf "$dest/Orbinkle.app"
  mv "$dest/.Orbinkle.neu.app" "$dest/Orbinkle.app"
  # Bis 1.5.1 hieß die App BoltType (gleiche Kennung, Einstellungen und Keys bleiben erhalten).
  if [ "$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$dest/BoltType.app/Contents/Info.plist" 2>/dev/null)" = "com.jojuworld.murmel" ]; then
    rm -rf "$dest/BoltType.app"
    echo "BoltType heißt jetzt Orbinkle. Nutzt du es mit KI-Assistenten? Dann trag es dort neu ein (Einstellungen → KI-Assistenten)."
  fi
  echo "Fertig: $dest/Orbinkle.app"
  [ -n "${ORBINKLE_NO_START:-}" ] || open "$dest/Orbinkle.app"
}
main "$@"
