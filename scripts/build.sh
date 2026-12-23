#!/bin/zsh
# Buduje Scenka.app bez Xcode: SwiftPM + ręczne złożenie paczki + podpis ad-hoc.
# W paczce jest też rozszerzenie tapet systemowych (Extension/, swiftc), dzięki
# któremu sceny wideo działają na ekranie blokady i jako wygaszacz.
#
#   scripts/build.sh              # build/Scenka.app (release)
#   scripts/build.sh --debug      # wersja debug
#   scripts/build.sh --install    # kopiuje do ~/Applications
#   scripts/build.sh --run        # uruchamia (po instalacji: z ~/Applications)
set -euo pipefail
ROOT="${0:A:h:h}"
cd "$ROOT"

CONFIG=release
INSTALL=0
RUN=0
for arg in "$@"; do
  case "$arg" in
    --debug) CONFIG=debug ;;
    --install) INSTALL=1 ;;
    --run) RUN=1 ;;
    *) echo "Nieznana opcja: $arg" >&2; exit 1 ;;
  esac
done

swift build -c "$CONFIG"
BIN="$(swift build -c "$CONFIG" --show-bin-path)"

APP="$ROOT/build/Scenka.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN/Scenka" "$APP/Contents/MacOS/Scenka"
cp "$ROOT/Resources/Info.plist" "$APP/Contents/Info.plist"
cp "$ROOT/Resources/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"   # scripts/make-icon.swift
rsync -a --delete --exclude '.DS_Store' "$ROOT/Resources/Scenes/" "$APP/Contents/Resources/Scenes/"
rsync -a --delete --exclude '.DS_Store' "$ROOT/Resources/Web/" "$APP/Contents/Resources/Web/"   # shared web players (Shadertoy)

# Rozszerzenie com.apple.wallpaper (uruchamia je systemowy WallpaperAgent).
# Punkt wejścia to NSExtensionMain z Foundation, jak w Xcode: dopiero on
# przygotowuje środowisko rozszerzenia i wywołuje nasze @main.
EXT_BUILD="$ROOT/.build/extension-$CONFIG"
mkdir -p "$EXT_BUILD"
if [[ $CONFIG == debug ]]; then OPT=(-Onone -g); else OPT=(-O); fi
swiftc "${OPT[@]}" -swift-version 5 -parse-as-library -target arm64-apple-macos26.0 \
  -module-name ScenkaWallpaper -import-objc-header "$ROOT/Extension/Bridging.h" \
  "$ROOT"/Extension/*.swift \
  -framework ExtensionFoundation -framework AppKit -framework AVFoundation -framework CoreMedia \
  -framework QuartzCore -framework IOSurface -framework CoreImage -framework CoreVideo \
  -Xlinker -e -Xlinker _NSExtensionMain \
  -o "$EXT_BUILD/ScenkaWallpaper"
APPEX="$APP/Contents/Extensions/ScenkaWallpaper.appex"
mkdir -p "$APPEX/Contents/MacOS"
cp "$EXT_BUILD/ScenkaWallpaper" "$APPEX/Contents/MacOS/ScenkaWallpaper"
cp "$ROOT/Extension/Info.plist" "$APPEX/Contents/Info.plist"

# Wersja release bez symboli debugowania: linker zapisuje w nich pełne ścieżki
# plików pośrednich, czyli katalog domowy osoby, która budowała aplikację.
if [[ $CONFIG == release ]]; then
  strip -S -x "$APP/Contents/MacOS/Scenka" "$APPEX/Contents/MacOS/ScenkaWallpaper"
fi
# Hardened runtime (także w podpisie ad hoc): system nie wczyta do Scenki obcych
# bibliotek (DYLD_INSERT_LIBRARIES) ani niepodpisanego kodu.
codesign --force --sign - --options runtime --entitlements "$ROOT/Extension/ScenkaWallpaper.entitlements" "$APPEX"

codesign --force --sign - --options runtime --entitlements "$ROOT/Resources/Scenka.entitlements" "$APP"
echo "Zbudowano: $APP"

LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister

stop_running() {
  if pgrep -x Scenka >/dev/null; then
    pkill -x Scenka || true
    sleep 0.7
  fi
}

TARGET="$APP"
if [[ $INSTALL == 1 ]]; then
  DEST="$HOME/Applications/Scenka.app"
  stop_running
  mkdir -p "$HOME/Applications"
  rm -rf "$DEST"
  cp -R "$APP" "$DEST"
  # Tylko jedna zarejestrowana kopia rozszerzenia: WallpaperAgent zapamiętuje ścieżkę.
  "$LSREGISTER" -u "$APP" 2>/dev/null || true
  "$LSREGISTER" -f "$DEST" || true
  TARGET="$DEST"
  echo "Zainstalowano: $DEST"
fi

if [[ $RUN == 1 ]]; then
  stop_running
  open "$TARGET"
  echo "Uruchomiono: $TARGET"
fi
