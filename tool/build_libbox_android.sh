#!/usr/bin/env bash
# Copyright (C) 2026 rustyraven <rustyraven@extera.xyz>
# SPDX-License-Identifier: AGPL-3.0-only

# Build the libbox Android AAR from the sing-box-extended sibling repo and
# copy it into this Flutter app's android/app/libs directory.
#
# Idempotent: safe to run repeatedly; it rebuilds and overwrites the AAR.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
APP_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
SING_BOX_DIR="$(cd "${APP_DIR}/../sing-box-extended" && pwd)"

DEST_DIR="${APP_DIR}/android/app/libs"
DEST_AAR="${DEST_DIR}/libbox.aar"

echo "[build_libbox_android] app dir:      ${APP_DIR}"
echo "[build_libbox_android] sing-box dir: ${SING_BOX_DIR}"

if [[ ! -f "${SING_BOX_DIR}/Makefile" ]]; then
  echo "error: sing-box-extended repo not found at ${SING_BOX_DIR}" >&2
  exit 1
fi

if ! command -v go >/dev/null 2>&1; then
  echo "error: go toolchain not found in PATH" >&2
  exit 1
fi

# lib_android invokes gomobile with -libname / -androidapi, which only exist in
# the sagernet/gomobile fork, not stock golang.org/x/mobile. Ensure the fork is
# installed via the repo's own lib_install target (idempotent check first).
if command -v gomobile >/dev/null 2>&1 && gomobile help bind 2>&1 | grep -q libname; then
  echo "[build_libbox_android] gomobile on PATH supports -libname; skipping lib_install"
else
  echo "[build_libbox_android] gomobile missing or lacks -libname (stock golang.org/x/mobile install?),"
  echo "[build_libbox_android] installing the sagernet/gomobile fork via 'make lib_install'..."
  make -C "${SING_BOX_DIR}" lib_install
fi

echo "[build_libbox_android] running 'make lib_android'..."
make -C "${SING_BOX_DIR}" lib_android

# Locate the produced AAR. The build_libbox tool writes libbox.aar into the
# repo root (its working directory), and if the sing-box-for-android sibling
# checkout exists it additionally copies it into its app/libs directory.
CANDIDATES=(
  "${SING_BOX_DIR}/libbox.aar"
  "${APP_DIR}/../sing-box-for-android/app/libs/libbox.aar"
)

SOURCE_AAR=""
for candidate in "${CANDIDATES[@]}"; do
  if [[ -f "${candidate}" ]]; then
    SOURCE_AAR="${candidate}"
    break
  fi
done

if [[ -z "${SOURCE_AAR}" ]]; then
  echo "error: libbox.aar not found after build. Checked:" >&2
  for candidate in "${CANDIDATES[@]}"; do
    echo "  - ${candidate}" >&2
  done
  exit 1
fi

mkdir -p "${DEST_DIR}"
cp -f "${SOURCE_AAR}" "${DEST_AAR}"

echo "[build_libbox_android] copied ${SOURCE_AAR} -> ${DEST_AAR}"
echo "[build_libbox_android] done."