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

# 1. HaloCore imports no UI, ML, media or system-integration framework. The import patterns of guards 1, 5
#    and 6 accept attributes and a Swift 6 access level (`public import`, `internal import`, ...).
IMPORTS='^[[:space:]]*(@[A-Za-z_]+[[:space:]]+)*((public|package|internal|fileprivate|private)[[:space:]]+)?import[[:space:]]+((class|struct|enum|protocol|func|var|let|typealias)[[:space:]]+)?(AppKit|Cocoa|SwiftUI|UIKit|CoreML|MLX[A-Za-z]*|FluidAudio|AV[A-Za-z]*|CoreAudio[A-Za-z]*|AudioToolbox|Speech|Metal[A-Za-z]*|Carbon)([.[:space:]]|$)'
report haloCoreImports "$(grep -rnE --include='*.swift' "$IMPORTS" Packages/HaloCore/Sources)"

# 2. HaloCore has no package dependencies.
report haloCoreManifest "$(grep -nF '.package(' Packages/HaloCore/Package.swift | sed 's|^|Packages/HaloCore/Package.swift:|')"

# 3. No literal colors outside the generated tokens and their resolver (tests are not scanned).
#    Each file is matched whole, so a call that swift-format wraps across lines is still found.
COLORS='(?:NS|CG)?Color(?:\.Resolved)?\(\s*(?:\.[A-Za-z0-9]+\s*,\s*)?(?:red|white|hue|gray|cyan|colorSpace|[a-z][A-Za-z0-9_]*(?:Red|White|Hue|Gray|Cyan))\s*:|#colorLiteral|(?<![0-9A-Za-z_])0x(?:_*[0-9A-Fa-f]){6}_*(?![0-9A-Fa-f_])'
report literalColors "$(COLORS="$COLORS" find App Packages/HaloUI/Sources -name '*.swift' \
    ! -path Packages/HaloUI/Sources/HaloUI/Generated/Tokens.swift ! -path Packages/HaloUI/Sources/HaloUI/ColorToken.swift \
    -exec perl -0777 -ne 'while (/$ENV{COLORS}/g) { print "$ARGV:", 1 + (substr($_, 0, $-[0]) =~ tr/\n//), ":\n" }' {} + \
    | sort -t: -k1,1 -k2,2n)"

# 4. Release entitlements never disable library validation.
report releaseEntitlements "$(grep -nF 'com.apple.security.cs.disable-library-validation' App/Halo.entitlements \
    | sed 's|^|App/Halo.entitlements:|')"

# 5. Only HaloML depends on ML packages: no other manifest names them, project.yml declares no
#    remote package, and no Swift file outside Packages/HaloML imports them.
ML_IMPORTS='^[[:space:]]*(@[A-Za-z_]+[[:space:]]+)*((public|package|internal|fileprivate|private)[[:space:]]+)?import[[:space:]]+((class|struct|enum|protocol|func|var|let|typealias)[[:space:]]+)?(MLX[A-Za-z]*|FluidAudio)([.[:space:]]|$)'
report mlConfinement "$(
    grep -HniE 'mlx-swift|ml-explore|FluidAudio' Packages/*/Package.swift | grep -v '^Packages/HaloML/Package.swift:'
    awk '/^[^[:space:]#]/ { p = ($0 ~ /^packages:/) } p && /^[[:space:]]+(url|github):/ { print FILENAME ":" FNR ":" }' project.yml
    grep -rnE --include='*.swift' --exclude-dir=.build "$ML_IMPORTS" App Services AppTests Packages | grep -v '^Packages/HaloML/'
)"

# 6. Only the app downloads models (add-model-store design.md D1, D10): no manifest but HaloModels names
#    swift-huggingface, no Swift file outside Packages/HaloModels imports a HuggingFace module, and no
#    service imports HaloModels.
HUB_IMPORTS='^[[:space:]]*(@[A-Za-z_]+[[:space:]]+)*((public|package|internal|fileprivate|private)[[:space:]]+)?import[[:space:]]+((class|struct|enum|protocol|func|var|let|typealias)[[:space:]]+)?HuggingFace[A-Za-z]*([.[:space:]]|$)'
MODELS_IMPORTS='^[[:space:]]*(@[A-Za-z_]+[[:space:]]+)*((public|package|internal|fileprivate|private)[[:space:]]+)?import[[:space:]]+((class|struct|enum|protocol|func|var|let|typealias)[[:space:]]+)?HaloModels([.[:space:]]|$)'
report hubConfinement "$(
    grep -HniE 'swift-huggingface' Packages/*/Package.swift | grep -v '^Packages/HaloModels/Package.swift:'
    grep -rnE --include='*.swift' --exclude-dir=.build "$HUB_IMPORTS" App Services AppTests Packages | grep -v '^Packages/HaloModels/'
    grep -rnE --include='*.swift' --exclude-dir=.build "$MODELS_IMPORTS" Services
)"

# 7. The brand images in HaloUI are byte copies of their Design/Brand/logo sources (add-permissions-onboarding D17).
report brandCopies "$(
    for copy in Packages/HaloUI/Sources/HaloUI/Resources/Brand/*.svg; do
        [ -e "$copy" ] || continue
        cmp -s "$copy" "Design/Brand/logo/$(basename "$copy")" || echo "$copy:1:"
    done
)"

# 8. Only the app links HaloPlatform (add-permissions-onboarding D3, D17): no other manifest names it and no
#    service imports it.
PLATFORM_IMPORTS='^[[:space:]]*(@[A-Za-z_]+[[:space:]]+)*((public|package|internal|fileprivate|private)[[:space:]]+)?import[[:space:]]+((class|struct|enum|protocol|func|var|let|typealias)[[:space:]]+)?HaloPlatform([.[:space:]]|$)'
report platformConfinement "$(
    grep -HniE 'HaloPlatform' Packages/*/Package.swift | grep -v '^Packages/HaloPlatform/Package.swift:'
    grep -rnE --include='*.swift' --exclude-dir=.build "$PLATFORM_IMPORTS" Services
)"

# 9. Input safety (add-dictation D3, D8, D18): no active event tap, no Chromium accessibility switch, no TCC reset
#    in shipping code, and no HID or session-level event posting outside the insbench harness (Halo posts to a
#    pid with CGEventPostToPid only).
report inputSafety "$(
    grep -rnE --include='*.swift' --exclude-dir=.build '\.defaultTap|AXManualAccessibility|AXEnhancedUserInterface|tccutil' \
        App Services Packages/*/Sources
    grep -rnE --include='*.swift' --exclude-dir=.build '\.post\(tap:|CGEventPost\(' App Services Packages/*/Sources \
        | grep -v '^Packages/HaloPlatform/Sources/insbench/'
)"

# 10. Only HaloPlatform reaches KeyboardShortcuts (add-dictation D2, D18): no Swift file outside
#     Packages/HaloPlatform/Sources/HaloPlatform imports it, and neither project.yml nor another manifest names it.
SHORTCUTS_IMPORTS='^[[:space:]]*(@[A-Za-z_]+[[:space:]]+)*((public|package|internal|fileprivate|private)[[:space:]]+)?import[[:space:]]+((class|struct|enum|protocol|func|var|let|typealias)[[:space:]]+)?KeyboardShortcuts([.[:space:]]|$)'
report shortcutsConfinement "$(
    grep -rnE --include='*.swift' --exclude-dir=.build "$SHORTCUTS_IMPORTS" App AppTests Services Packages \
        | grep -v '^Packages/HaloPlatform/Sources/HaloPlatform/'
    grep -HnF 'KeyboardShortcuts' project.yml Packages/*/Package.swift | grep -v '^Packages/HaloPlatform/Package.swift:'
)"

# 11. The Privacy Policy and Terms bundled in the app are byte copies of docs/legal (add-app-settings).
report legalCopies "$(
    for name in privacy terms; do
        copy="App/Resources/Legal/${name}.md"
        source="docs/legal/${name}.md"
        if [ ! -f "$copy" ] || [ ! -f "$source" ] || ! cmp -s "$copy" "$source"; then
            echo "${copy}:1:"
        fi
    done
)"

exit $failed
