#!/usr/bin/env bash
# Source guards run by `make lint` (design.md D11). One ok/FAIL line per guard;
# exits 1 if any guard failed. Usage: Scripts/lint-guards.sh
set -uo pipefail

cd "$(dirname "$0")/.."
failed=0

# report <guard> <hits as file:line:text lines, empty when ok>
report() {
    if [ -z "$2" ]; then
        echo "ok $1"
    else
        while IFS= read -r hit; do
            echo "FAIL $1: $(printf '%s' "$hit" | cut -d: -f1-2)"
        done <<< "$2"
        failed=1
    fi
}

# 1. HaloCore imports no UI, ML, media or system-integration framework.
IMPORTS='^[[:space:]]*(@[A-Za-z_]+[[:space:]]+)*import[[:space:]]+((class|struct|enum|protocol|func|var|let|typealias)[[:space:]]+)?(AppKit|Cocoa|SwiftUI|UIKit|CoreML|MLX[A-Za-z]*|FluidAudio|AV[A-Za-z]*|CoreAudio[A-Za-z]*|AudioToolbox|Speech|Metal[A-Za-z]*|Carbon)([.[:space:]]|$)'
report haloCoreImports "$(grep -rnE --include='*.swift' "$IMPORTS" Packages/HaloCore/Sources)"

# 2. HaloCore has no package dependencies.
report haloCoreManifest "$(grep -nF '.package(' Packages/HaloCore/Package.swift | sed 's|^|Packages/HaloCore/Package.swift:|')"

# 3. No literal colors outside the generated tokens and their resolver (tests are not scanned).
COLORS='(NS|CG)?Color\((\.[A-Za-z0-9]+,[[:space:]]*)?(red|srgbRed|calibratedRed|deviceRed|displayP3Red|white|calibratedWhite|hue):|#colorLiteral|0x[0-9A-Fa-f]{6}([^0-9A-Fa-f]|$)'
report literalColors "$(grep -rnE --include='*.swift' "$COLORS" App Packages/HaloUI/Sources \
    | grep -v -e '^Packages/HaloUI/Sources/HaloUI/Generated/' -e '^Packages/HaloUI/Sources/HaloUI/ColorToken.swift:')"

# 4. Release entitlements never disable library validation.
report releaseEntitlements "$(grep -nF 'com.apple.security.cs.disable-library-validation' App/Halo.entitlements \
    | sed 's|^|App/Halo.entitlements:|')"

exit $failed
