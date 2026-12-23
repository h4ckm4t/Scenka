#!/bin/zsh
# Instaluje Scenkę ze źródeł, bez ostrzeżeń Gatekeepera (aplikacja zbudowana na
# Twoim Macu nie ma znacznika „pobrane z internetu”):
#
#   curl -fsSL https://raw.githubusercontent.com/h4ckm4t/Scenka/main/scripts/install.sh | zsh
#
# Potrzebne są Command Line Tools (skrypt poprosi o nie). yt-dlp i ffmpeg do
# importu z YouTube instaluje przez Homebrew, jeśli Homebrew jest. Źródła trafiają
# do ~/Library/Application Support/Scenka/Source, a aplikacja do ~/Applications.
# Ponowne uruchomienie skryptu aktualizuje Scenkę.
set -euo pipefail
REPO="${SCENKA_REPO:-https://github.com/h4ckm4t/Scenka.git}"
SRC="${SCENKA_SRC:-$HOME/Library/Application Support/Scenka/Source}"

say() { print -P "%F{green}==>%f $*"; }
fail() { print -P "%F{red}Błąd:%f $*" >&2; exit 1; }

[[ $(uname -s) == Darwin ]] || fail "Scenka działa tylko na macOS."
[[ $(uname -m) == arm64 ]] || fail "Potrzebny Mac z procesorem Apple (M1 lub nowszy)."
major=$(sw_vers -productVersion | cut -d. -f1)
(( major >= 15 )) || fail "Potrzebny macOS 15 lub nowszy (masz $(sw_vers -productVersion))."

if ! xcode-select -p >/dev/null 2>&1 || ! xcrun --find swift >/dev/null 2>&1; then
  say "Brakuje Command Line Tools. Otwieram instalator Apple; po instalacji uruchom ten skrypt jeszcze raz."
  xcode-select --install 2>/dev/null || true
  exit 1
fi

# Homebrew bywa poza PATH w powłoce uruchomionej przez curl | zsh.
for brew in /opt/homebrew/bin/brew /usr/local/bin/brew; do
  [[ -x $brew ]] && { eval "$($brew shellenv)"; break; }
done
if command -v brew >/dev/null; then
  for tool in yt-dlp ffmpeg; do
    command -v $tool >/dev/null || { say "Instaluję $tool (Homebrew)…"; brew install $tool; }
  done
else
  say "Nie ma Homebrew: Scenka zadziała, ale import z YouTube i plików potrzebuje yt-dlp i ffmpeg (https://brew.sh)."
fi

if [[ -d "$SRC/.git" ]]; then
  say "Aktualizuję źródła: $SRC"
  git -C "$SRC" pull --ff-only --quiet
else
  say "Pobieram źródła do: $SRC"
  mkdir -p "${SRC:h}"
  git clone --depth 1 --quiet "$REPO" "$SRC"
fi

say "Buduję (za pierwszym razem 2–3 minuty)…"
"$SRC/scripts/build.sh" --install --run
say "Gotowe: ~/Applications/Scenka.app. Scenka to ikona w pasku menu."
