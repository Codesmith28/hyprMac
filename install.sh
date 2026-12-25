#!/bin/sh
# Install the latest hyprMac release:
#
#   curl -fsSL https://raw.githubusercontent.com/Codesmith28/hyprMac/main/install.sh | sh
#
# Downloads hyprMac-<version>.zip, checks its sha256, then runs the installer from inside the
# app, the same one `make install` uses (it also links the `hyprmac` command into ~/.local/bin). Options go on `sh`, after the pipe:
#   DRY_RUN=1             print what would change
#   HYPRMAC_ZIP=file.zip  use a local zip (and file.zip.sha256, if there is one) instead of downloading
set -eu

# Releases are arm64 only. A Rosetta shell reports x86_64 on Apple silicon, so ask the hardware too.
if [ "$(uname -m)" != arm64 ] && [ "$(sysctl -n hw.optional.arm64 2>/dev/null)" != 1 ]; then
    echo "The hyprMac release is built for Apple silicon only; nothing was changed." >&2
    exit 1
fi

repo=Codesmith28/hyprMac
dry=${DRY_RUN:-0}
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

if [ -n "${HYPRMAC_ZIP:-}" ]; then
    zip=$HYPRMAC_ZIP
else
    # Some networks have one unreachable GitHub edge address; without a short connect timeout
    # curl waits about a minute on it before trying the next one. Retries pick another address.
    latest=$(curl -fsSIL --connect-timeout 10 --retry 3 --retry-all-errors -o /dev/null -w '%{url_effective}' "https://github.com/$repo/releases/latest")
    ver=${latest##*/v}
    echo "Downloading hyprMac $ver"
    base="https://github.com/$repo/releases/download/v$ver/hyprMac-$ver.zip"
    zip=$tmp/hyprMac-$ver.zip
    curl -fsSL --connect-timeout 10 --retry 3 --retry-all-errors -o "$zip" "$base"
    curl -fsSL --connect-timeout 10 --retry 3 --retry-all-errors -o "$zip.sha256" "$base.sha256"
fi

if [ -f "$zip.sha256" ]; then
    want=$(cut -d ' ' -f 1 "$zip.sha256")
    got=$(shasum -a 256 "$zip" | cut -d ' ' -f 1)
    [ "$want" = "$got" ] || { echo "Checksum mismatch, not installing." >&2; exit 1; }
else
    echo "No .sha256 next to the zip, skipping the checksum."
fi

/usr/bin/ditto -x -k "$zip" "$tmp/x"
app=$tmp/x/hyprMac.app
[ -x "$app/Contents/MacOS/hyprMac" ] || { echo "No hyprMac.app in the zip." >&2; exit 1; }
xattr -dr com.apple.quarantine "$app" 2>/dev/null || true

if [ "$dry" = 1 ]; then flag=--dry-run; else flag=; fi
# shellcheck disable=SC2086
APP_SRC=$app "$app/Contents/Resources/scripts/install.sh" $flag
