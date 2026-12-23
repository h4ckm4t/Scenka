#!/bin/zsh
# Paczka do pobrania z GitHuba: dist/Scenka-<wersja>.dmg z aplikacją, skrótem do
# folderu Aplikacje i krótką instrukcją. Aplikacja jest podpisana ad hoc (bez
# konta Apple Developer), więc przy pierwszym uruchomieniu macOS o nią zapyta.
#
#   scripts/package.sh
set -euo pipefail
ROOT="${0:A:h:h}"
cd "$ROOT"

scripts/build.sh
VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" Resources/Info.plist)
DIST="$ROOT/dist"
STAGE="$DIST/Scenka $VERSION"
DMG="$DIST/Scenka-$VERSION.dmg"
rm -rf "$STAGE" "$DMG"
mkdir -p "$STAGE"
ditto build/Scenka.app "$STAGE/Scenka.app"
ln -s /Applications "$STAGE/Aplikacje"
cp scripts/dmg-readme.txt "$STAGE/Przeczytaj.txt"
hdiutil create -quiet -volname "Scenka $VERSION" -srcfolder "$STAGE" -fs HFS+ -format UDZO \
  -imagekey zlib-level=9 -ov "$DMG"
rm -rf "$STAGE"
echo "Gotowe: $DMG ($(du -h "$DMG" | cut -f1))"
shasum -a 256 "$DMG"
