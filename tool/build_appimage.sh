#!/usr/bin/env bash
# Copyright (C) 2026 rustyraven <rustyraven@extera.xyz>
# SPDX-License-Identifier: AGPL-3.0-only

# Assembles appimage/Ghost.AppDir from an existing Linux release bundle and
# runs appimagetool over it. Packaging follows Extera Next's
# scripts/build-appimage.sh, with the sing-box binary added to the image.
#
# Build the bundle and the engine first:
#   flutter build linux --release
#   ./tool/build_singbox_desktop.sh
#   ./tool/build_appimage.sh [x64|arm64]
set -euo pipefail

cd "$(dirname "$0")/.."

arch="${1:-x64}"

case "$arch" in
  x64)
    appimage_arch=x86_64
    singbox_arch=amd64
    ;;
  arm64)
    appimage_arch=aarch64
    singbox_arch=arm64
    ;;
  *)
    echo "Unsupported architecture: $arch" >&2
    exit 1
    ;;
esac

bundle="build/linux/$arch/release/bundle"
appdir="appimage/Ghost.AppDir"
singbox_source="assets/singbox/sing-box-linux-$singbox_arch"

if [ ! -d "$bundle" ]; then
  echo "Missing $bundle. Run 'flutter build linux --release' first." >&2
  exit 1
fi

if [ ! -f "$singbox_source" ]; then
  echo "Missing $singbox_source. Run './tool/build_singbox_desktop.sh' first." >&2
  exit 1
fi

if ! command -v appimagetool >/dev/null 2>&1; then
  echo "appimagetool not found. Install it with ./tool/install_appimagetool.sh" >&2
  exit 1
fi

rm -rf "$appdir"
mkdir -p "$appdir/usr/share/icons" "$appdir/assets/singbox"
cp -r "$bundle"/. "$appdir/"
cp appimage/Ghost.desktop "$appdir/"
cp assets/icon/icon.svg "$appdir/ghost.svg"
install -m 755 appimage/AppRun "$appdir/AppRun"
# Ghost resolves the engine next to the executable / current AppDir, so ship
# it in the image instead of relying on Flutter's asset bundle.
install -m 755 "$singbox_source" "$appdir/assets/singbox/"

output="appimage/Ghost-$appimage_arch.AppImage"
rm -f "$output"
ARCH="$appimage_arch" appimagetool "$appdir" "$output"

echo "Built $output"
