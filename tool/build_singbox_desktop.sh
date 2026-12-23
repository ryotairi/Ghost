#!/usr/bin/env bash
# Copyright (C) 2026 rustyraven <rustyraven@extera.xyz>
# SPDX-License-Identifier: AGPL-3.0-only

# Build the sing-box desktop binary (with all extended feature tags) from the
# sing-box-extended sibling repo and place it into this Flutter app's
# assets/singbox directory as sing-box-<os>-<arch>.
#
# Idempotent: safe to run repeatedly; it rebuilds and overwrites the binary.
#
# Linux TUN mode: creating the tun interface and installing routes needs
# CAP_NET_ADMIN, which a regular user process does not have. The app asks for
# the user's sudo password at connect time and runs sing-box through sudo
# (sudo relays SIGTERM to sing-box, so stopping the tunnel still works).
# Alternatively, grant the capability to the binary once - then no password
# is needed at all:
#   sudo setcap cap_net_admin,cap_net_raw+ep assets/singbox/sing-box-linux-amd64
# Proxy mode works without any capability.
#
# Windows TUN mode: run Ghost itself as administrator (sing-box needs an
# elevated process for wintun/route setup). Windows proxy mode needs no
# elevation.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
APP_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
SING_BOX_DIR="$(cd "${APP_DIR}/../sing-box-extended" && pwd)"

TAGS="with_gvisor,with_quic,with_dhcp,with_wireguard,with_utls,with_clash_api,with_acme,with_masque,with_mtproxy,with_trusttunnel,with_call,with_sudoku,with_openvpn,with_openconnect,with_tailscale,with_manager"

# Map uname -s to an OS name.
case "$(uname -s)" in
  Darwin) OS="macos" ;;
  Linux) OS="linux" ;;
  MINGW*|MSYS*) OS="windows" ;;
  *)
    echo "error: unsupported OS: $(uname -s)" >&2
    exit 1
    ;;
esac

# Map uname -m to an architecture name.
case "$(uname -m)" in
  x86_64|amd64) ARCH="amd64" ;;
  aarch64|arm64) ARCH="arm64" ;;
  *)
    echo "error: unsupported architecture: $(uname -m)" >&2
    exit 1
    ;;
esac

OUT_DIR="${APP_DIR}/assets/singbox"
OUT_PATH="${OUT_DIR}/sing-box-${OS}-${ARCH}"

echo "[build_singbox_desktop] os/arch:        ${OS}/${ARCH}"
echo "[build_singbox_desktop] sing-box dir:   ${SING_BOX_DIR}"
echo "[build_singbox_desktop] output path:    ${OUT_PATH}"

if [[ ! -d "${SING_BOX_DIR}/cmd/sing-box" ]]; then
  echo "error: sing-box-extended repo not found at ${SING_BOX_DIR}" >&2
  exit 1
fi

if ! command -v go >/dev/null 2>&1; then
  echo "error: go toolchain not found in PATH" >&2
  exit 1
fi

mkdir -p "${OUT_DIR}"

echo "[build_singbox_desktop] building with tags: ${TAGS}"
# -trimpath rewrites the absolute paths Go embeds in the binary (build dir,
# GOMODCACHE, /home/<user>/...) to module@version/... so the shipped engine
# does not leak the build machine's layout.
(
  cd "${SING_BOX_DIR}"
  go build -trimpath -tags "${TAGS}" -o "${OUT_PATH}" ./cmd/sing-box
)

chmod +x "${OUT_PATH}"

echo "[build_singbox_desktop] built ${OUT_PATH}"
echo "[build_singbox_desktop] done."