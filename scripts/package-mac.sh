#!/bin/bash
# Baut das Weitergabe-Paket dist/BoltType-<Version>-macOS.dmg (Apple Silicon + Intel).
# Bewusst Ad-hoc-signiert: ein persönliches Entwickler-Zertifikat würde Name/E-Mail in die Signatur schreiben
# und hilft ohne Notarisierung ohnehin nicht gegen die Gatekeeper-Warnung.
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" Resources/Info.plist)
BOLTTYPE_UNIVERSAL=1 BOLTTYPE_SIGN_IDENTITY="-" ./scripts/build.sh

STAGE=$(mktemp -d)
trap 'rm -rf "$STAGE"' EXIT
cp -R build/BoltType.app "$STAGE/BoltType.app"
ln -s /Applications "$STAGE/Programme"
cp packaging/mac/LIESMICH.txt "$STAGE/LIESMICH.txt"

mkdir -p dist
OUT="dist/BoltType-$VERSION-macOS.dmg"
rm -f "$OUT"
hdiutil create -volname "BoltType $VERSION" -srcfolder "$STAGE" -ov -format UDZO "$OUT" >/dev/null
shasum -a 256 "$OUT" | tee "$OUT.sha256"
echo "Paket: $OUT"
