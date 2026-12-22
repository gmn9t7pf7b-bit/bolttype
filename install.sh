#!/bin/bash
# BoltType für macOS installieren oder aktualisieren:
#   curl -fsSL https://raw.githubusercontent.com/gmn9t7pf7b-bit/bolttype/main/install.sh | bash
# Lädt die aktuelle Version, prüft SHA-256 und Signatur, kopiert die App nach „Programme“ und startet sie.
set -euo pipefail

main() {
  local base="https://github.com/gmn9t7pf7b-bit/bolttype/releases/latest/download"
  local dmg="BoltType-macOS.dmg" want have dest
  [ "$(uname -s)" = "Darwin" ] || { echo "Dieses Skript ist für macOS."; exit 1; }
  [ "$(sw_vers -productVersion | cut -d. -f1)" -ge 14 ] || { echo "BoltType braucht macOS 14 oder neuer."; exit 1; }

  TMP=$(mktemp -d)
  MNT="$TMP/mnt"
  trap 'hdiutil detach "$MNT" -quiet >/dev/null 2>&1 || true; rm -rf "$TMP"' EXIT

  echo "Lade BoltType …"
  curl -fL --proto '=https' --proto-redir '=https' --progress-bar -o "$TMP/$dmg" "$base/$dmg"
  curl -fsSL --proto '=https' --proto-redir '=https' -o "$TMP/sums" "$base/SHA256SUMS.txt"
  want=$(awk -v f="$dmg" '$2 == f { print $1 }' "$TMP/sums")
  have=$(shasum -a 256 "$TMP/$dmg" | awk '{ print $1 }')
  [ -n "$want" ] && [ "$want" = "$have" ] || { echo "Prüfsumme stimmt nicht – abgebrochen."; exit 1; }

  mkdir "$MNT"
  hdiutil attach "$TMP/$dmg" -nobrowse -readonly -quiet -mountpoint "$MNT"
  codesign --verify --deep --strict "$MNT/BoltType.app"
  [ "$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$MNT/BoltType.app/Contents/Info.plist")" = "com.jojuworld.murmel" ] \
    || { echo "Unerwartete App im Paket – abgebrochen."; exit 1; }

  dest="${BOLTTYPE_DEST:-/Applications}"
  [ -w "$dest" ] || { dest="$HOME/Applications"; mkdir -p "$dest"; }
  # Erst vollständig kopieren, dann tauschen – so bleibt bei einem Fehler die alte Version erhalten.
  rm -rf "$dest/.BoltType.neu.app"
  ditto "$MNT/BoltType.app" "$dest/.BoltType.neu.app"
  if [ -z "${BOLTTYPE_NO_START:-}" ]; then
    osascript -e 'if application id "com.jojuworld.murmel" is running then tell application id "com.jojuworld.murmel" to quit' >/dev/null 2>&1 || true
  fi
  rm -rf "$dest/BoltType.app"
  mv "$dest/.BoltType.neu.app" "$dest/BoltType.app"
  echo "Fertig: $dest/BoltType.app"
  [ -n "${BOLTTYPE_NO_START:-}" ] || open "$dest/BoltType.app"
}
main "$@"
