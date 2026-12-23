# Ghost AppImage

Ghost can be distributed as an AppImage, using the same packaging flow as
Extera Next.

## Prerequisites

- `appimagetool` on `PATH` (see `tool/install_appimagetool.sh`);
- a Linux release bundle and the matching sing-box binary.

```shell
flutter build linux --release

# Build sing-box for the current host arch if it is not present yet.
./tool/build_singbox_desktop.sh
```

## Building

```shell
# assemble appimage/Ghost.AppDir and run appimagetool
./tool/build_appimage.sh          # or: ./tool/build_appimage.sh arm64
```

The result lands in `appimage/Ghost-<arch>.AppImage` (`x86_64` / `aarch64`).

The AppDir contains the Flutter bundle, the desktop entry/icon and the
sing-box binary under `assets/singbox/`, so the tunnel engine works without
any host installation.

In build containers without `/dev/fuse`, run the packaging step with
`APPIMAGE_EXTRACT_AND_RUN=1` so appimagetool self-extracts instead of mounting.
