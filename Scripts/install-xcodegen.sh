#!/usr/bin/env bash
# Installs the pinned XcodeGen into .tools/xcodegen. The archive's SHA-256 is
# checked on every run and the binary is re-extracted from the verified archive,
# so no unverified XcodeGen ever runs (design.md D2).
set -euo pipefail

XCODEGEN_VERSION="2.49.0"
XCODEGEN_URL="https://github.com/yonaskolb/XcodeGen/releases/download/2.49.0/xcodegen.zip"
XCODEGEN_SHA256="ae5598b33a19ad1e23e775d6648f97375c3529c970905f489358a21055b65e53"

root="$(git rev-parse --show-toplevel)"
tools="$root/.tools"
archive="$tools/xcodegen-$XCODEGEN_VERSION.zip"
install_dir="$tools/xcodegen"

mkdir -p "$tools"

if [ ! -e "$archive" ]; then
    echo "Downloading XcodeGen $XCODEGEN_VERSION"
    curl -fsSL -o "$archive.part" "$XCODEGEN_URL"
    mv "$archive.part" "$archive"
fi

actual="$(shasum -a 256 "$archive" | awk '{print $1}')"
if [ "$actual" != "$XCODEGEN_SHA256" ]; then
    echo "error: XcodeGen archive checksum mismatch" >&2
    echo "  expected: $XCODEGEN_SHA256" >&2
    echo "  actual:   $actual" >&2
    rm -rf "$archive" "$install_dir"
    exit 1
fi

rm -rf "$install_dir"
unzip -q "$archive" -d "$tools"

if [ ! -x "$install_dir/bin/xcodegen" ] || [ ! -d "$install_dir/share/xcodegen/SettingPresets" ]; then
    echo "error: XcodeGen archive did not unpack to $install_dir as expected" >&2
    exit 1
fi

echo "XcodeGen $XCODEGEN_VERSION installed at .tools/xcodegen"
