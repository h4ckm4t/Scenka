#!/bin/bash
# Builds dist/scenka_<version>_amd64.deb. Run it on Ubuntu 24.04 or Pop!_OS 24.04.
set -euo pipefail
cd "$(dirname "$0")"

target=${CARGO_TARGET_DIR:-$PWD/target}
cargo build --release --locked
(cd window && CARGO_TARGET_DIR="$target/window" cargo build --release --locked)

version=$(sed -n 's/^version = "\(.*\)"/\1/p' Cargo.toml | head -1)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
root=$work/scenka
id=io.github.h4ckm4t.Scenka

install -Dm755 "$target/release/scenka" "$root/usr/bin/scenka"
install -Dm755 "$target/window/release/scenka-window" "$root/usr/bin/scenka-window"
install -Dm644 packaging/$id.desktop "$root/usr/share/applications/$id.desktop"
for size in 256 512; do
    install -Dm644 packaging/icon-$size.png "$root/usr/share/icons/hicolor/${size}x$size/apps/$id.png"
done
doc=$root/usr/share/doc/scenka
install -Dm644 ../LICENSE "$doc/copyright"
install -Dm644 assets/OFL.txt "$doc/OFL.txt"
python3 packaging/licenses.py . window | gzip -9n > "$doc/THIRD_PARTY.txt.gz"
chmod 644 "$doc/THIRD_PARTY.txt.gz"

# The libraries the programs are linked with; the rest they open while running.
mkdir -p "$work/debian" "$root/DEBIAN"
touch "$work/debian/control"
libraries=$(cd "$work" && dpkg-shlibdeps -O scenka/usr/bin/scenka scenka/usr/bin/scenka-window 2>/dev/null | sed -n 's/^shlibs:Depends=//p')
cat > "$root/DEBIAN/control" <<CONTROL
Package: scenka
Version: $version
Architecture: amd64
Maintainer: s3ga <s3ga@cyber7.eu>
Installed-Size: $(du -sk "$root/usr" | cut -f1)
Depends: $libraries, libegl1, ffmpeg, gstreamer1.0-plugins-base, gstreamer1.0-plugins-good, gstreamer1.0-plugins-bad
Recommends: gstreamer1.0-libav
Section: utils
Priority: optional
Homepage: https://github.com/h4ckm4t/Scenka
Description: animated wallpapers for COSMIC and other Wayland desktops
 Matrix code rain and soft colour motion drawn live by the graphics card, and
 looping videos from disk or YouTube, under the windows of any desktop with
 the wlr-layer-shell protocol (COSMIC, Sway, Hyprland; not GNOME).
CONTROL

mkdir -p dist
dpkg-deb --root-owner-group --build "$root" "dist/scenka_${version}_amd64.deb"
