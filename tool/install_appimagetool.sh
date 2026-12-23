#!/usr/bin/env bash
# Copyright (C) 2026 rustyraven <rustyraven@extera.xyz>
# SPDX-License-Identifier: AGPL-3.0-only

# Installs appimagetool, as in Extera Next's CI. APPIMAGETOOL_INSTALL_DIR can
# point at a user-writable directory to avoid sudo (remember to put it on
# PATH afterwards).
set -euo pipefail

target="${APPIMAGETOOL_INSTALL_DIR:-/usr/local/bin}/appimagetool"

if [ -x "$target" ]; then
  echo "appimagetool already installed."
  exit 0
fi

sudo=""
mkdir -p "$(dirname "$target")"
if [ "$(id -u)" -ne 0 ] && [ ! -w "$(dirname "$target")" ]; then
  sudo="sudo"
fi

case "$(uname -m)" in
  x86_64) arch=x86_64 ;;
  aarch64 | arm64) arch=aarch64 ;;
  *) echo "Unsupported architecture: $(uname -m)" >&2; exit 1 ;;
esac

url="https://github.com/AppImage/AppImageKit/releases/download/continuous/appimagetool-${arch}.AppImage"
$sudo curl -fsSL -o "$target" "$url"
$sudo chmod +x "$target"

echo "Installed $target"
