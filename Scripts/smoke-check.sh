#!/usr/bin/env bash
# Structural smoke check of a built Halo.app (design.md D12). One ok/FAIL line per check;
# exits 1 if any check failed. The configuration selects the expected bundle ids and signer
# (add-dev-signing design.md D8). Usage: Scripts/smoke-check.sh <path to Halo.app> <Debug|Release>
set -uo pipefail

ARCHIVO_SHA256=0e094a7d3c7c4c25cf1310c4b30014f1dae9332220b1c2c88f4fa996f0b05053
MARTIAN_SHA256=c3467843ec1c2574b05fbcfd7147c7bfbcf63ddca8fc2bcb9d117f1bfb1b22e7

if [ $# -ne 2 ] || [ ! -d "$1" ] || { [ "$2" != Debug ] && [ "$2" != Release ]; }; then
    echo "usage: $0 <path to Halo.app> <Debug|Release>" >&2
    exit 2
fi
APP=${1%/}
CONFIG=$2
if [ "$CONFIG" = Debug ]; then BUNDLE_ID=io.github.camkeith.halo.dev; else BUNDLE_ID=io.github.camkeith.halo; fi
ROOT=$(cd "$(dirname "$0")/.." && pwd)
XPC="$APP/Contents/XPCServices"
SPEECH="$XPC/HaloSpeech.xpc"
LLM="$XPC/HaloLLM.xpc"
FONTS="$APP/Contents/Resources/HaloUI_HaloUI.bundle/Contents/Resources/Fonts"
failed=0

report() { # report <number> <name> <problem, empty when ok>
    if [ -z "$3" ]; then
        echo "ok $1 $2"
    else
        echo "FAIL $1 $2: ${3%; }"
        failed=1
    fi
}

plist() { plutil -extract "$2" raw "$1/Contents/Info.plist" 2>/dev/null; }
executable() { echo "$1/Contents/MacOS/$(plist "$1" CFBundleExecutable)"; }

# 1. Exactly the two services are embedded.
p=""
for s in HaloSpeech.xpc HaloLLM.xpc; do
    [ -d "$XPC/$s" ] || p+="missing $s; "
done
for e in "$XPC"/*; do
    [ -e "$e" ] || continue
    case "$(basename "$e")" in HaloSpeech.xpc | HaloLLM.xpc) ;; *) p+="unexpected $(basename "$e"); " ;; esac
done
report 1 xpc-services "$p"

# 2. Bundle identifiers, and one version and build across all three bundles.
p=""
for pair in "$APP=$BUNDLE_ID" "$SPEECH=$BUNDLE_ID.speech" "$LLM=$BUNDLE_ID.llm"; do
    b=${pair%=*} want=${pair##*=}
    got=$(plist "$b" CFBundleIdentifier)
    [ "$got" = "$want" ] || p+="$(basename "$b") id '$got' (want $want); "
done
v=$(plist "$APP" CFBundleShortVersionString) n=$(plist "$APP" CFBundleVersion)
for b in "$SPEECH" "$LLM"; do
    if [ "$(plist "$b" CFBundleShortVersionString)" != "$v" ] || [ "$(plist "$b" CFBundleVersion)" != "$n" ]; then
        p+="$(basename "$b") version differs from app $v ($n); "
    fi
done
report 2 bundle-ids-and-versions "$p"

# 3. Minimum macOS.
p=""
for b in "$APP" "$SPEECH" "$LLM"; do
    got=$(plist "$b" LSMinimumSystemVersion)
    [ "$got" = 26.0 ] || p+="$(basename "$b") '$got'; "
done
report 3 minimum-macos "$p"

# 4. arm64-only executables.
p=""
for b in "$APP" "$SPEECH" "$LLM"; do
    got=$(lipo -archs "$(executable "$b")" 2>/dev/null)
    [ "$got" = arm64 ] || p+="$(basename "$b") '$got'; "
done
report 4 arm64-only "$p"

# 5. Signature verifies, nested code included (verification only; never sign with --deep).
p=""
out=$(codesign --verify --strict --deep "$APP" 2>&1) || p=$(echo "$out" | head -1)
report 5 signature "$p"

# 6. Hardened Runtime flag on all three bundles.
p=""
for b in "$APP" "$SPEECH" "$LLM"; do
    codesign -d --verbose=2 "$b" 2>&1 | grep -E '^CodeDirectory .*flags=.*runtime' >/dev/null || p+="$(basename "$b") lacks runtime; "
done
report 6 hardened-runtime "$p"

# 7. MLX's metallib only inside HaloLLM.xpc.
p=""
[ -n "$(find "$LLM" -name default.metallib 2>/dev/null)" ] || p+="none in HaloLLM.xpc; "
for f in $(find "$APP" -name default.metallib -not -path "$LLM/*" 2>/dev/null); do p+="unexpected $f; "; done
report 7 metallib-confinement "$p"

# 8. Pinned fonts and their licenses; no other font files. Compared by basename: the bracketed
# names never go into a find pattern or a glob.
p=""
archivo=0 martian=0
while IFS= read -r f; do
    [ -n "$f" ] || continue
    name=$(basename "$f") sum=$(shasum -a 256 "$f" | cut -d' ' -f1)
    if [ "$(dirname "$f")" = "$FONTS" ] && [ "$name" = 'Archivo[wdth,wght].ttf' ] && [ "$sum" = "$ARCHIVO_SHA256" ]; then
        archivo=1
    elif [ "$(dirname "$f")" = "$FONTS" ] && [ "$name" = 'MartianMono[wdth,wght].ttf' ] && [ "$sum" = "$MARTIAN_SHA256" ]; then
        martian=1
    else
        p+="unexpected or altered font $f; "
    fi
done < <(find "$APP" \( -name '*.ttf' -o -name '*.otf' \) 2>/dev/null)
[ "$archivo" = 1 ] || p+="Archivo missing; "
[ "$martian" = 1 ] || p+="Martian Mono missing; "
for l in OFL-Archivo.txt OFL-MartianMono.txt; do [ -f "$FONTS/$l" ] || p+="missing $l; "; done
report 8 fonts "$p"

# 9. Compiled app icon.
p=""
[ -f "$APP/Contents/Resources/Assets.car" ] || p+="missing Assets.car; "
got=$(plist "$APP" CFBundleIconName)
[ "$got" = Halo ] || p+="CFBundleIconName '$got'; "
report 9 app-icon "$p"

# 10. Menu bar images (plain and listening, add-dictation D18) copied byte for byte from Design/Brand, not merged
#     into a TIFF.
p=""
for i in halo-menubar-18.png halo-menubar-18@2x.png halo-menubar-listening-18.png halo-menubar-listening-18@2x.png; do
    cmp -s "$APP/Contents/Resources/$i" "$ROOT/Design/Brand/MenuBar/$i" || p+="$i differs or is missing; "
done
[ ! -e "$APP/Contents/Resources/halo-menubar-18.tiff" ] || p+="halo-menubar-18.tiff exists; "
report 10 menubar-images "$p"

# 11. No frameworks inside the services and no HaloCore.framework anywhere (the test host's
# XCTest frameworks in Contents/Frameworks are allowed).
p=""
for f in $(find "$SPEECH" "$LLM" -name '*.framework' 2>/dev/null); do p+="$(basename "$f") in ${f#"$XPC"/}; "; done
for f in $(find "$APP" -name HaloCore.framework 2>/dev/null); do p+="HaloCore.framework at ${f#"$APP"/}; "; done
report 11 no-embedded-frameworks "$p"

# 12. FluidAudio stays in HaloSpeech, and the language model modules (mlx-swift-lm's MLXLMCommon,
# swift-transformers' Tokenizers, swift-jinja) stay in HaloLLM (add-llm-service D2), matched by their
# Swift mangled module prefixes. A module reference is followed by the length of the next identifier, so the
# trailing digit keeps word-substituted identifiers (HaloCore's EngineVersion init `...0H5JinjaAC...`) out.
# Debug builds keep the app's code in Halo.debug.dylib.
p=""
LM_SYMBOLS='(^|[^0-9])(11MLXLMCommon|10Tokenizers|5Jinja)[0-9]'
bins=("$(executable "$APP")" "$(executable "$LLM")" "$(executable "$SPEECH")")
[ -f "$APP/Contents/MacOS/Halo.debug.dylib" ] && bins+=("$APP/Contents/MacOS/Halo.debug.dylib")
for b in "${bins[@]}"; do
    if [ ! -f "$b" ]; then
        p+="missing ${b#"$APP"/}; "
        continue
    fi
    # Captured first and searched through a here-string: with pipefail, grep -q closing a pipe early
    # fails its writer with SIGPIPE, which would read as no match.
    symbols=$(nm -j "$b" 2>/dev/null)
    if [ "$b" != "$(executable "$SPEECH")" ] && grep -q FluidAudio <<< "$symbols"; then
        p+="FluidAudio symbols in $(basename "$b"); "
    fi
    if [ "$b" != "$(executable "$LLM")" ] && grep -qE "$LM_SYMBOLS" <<< "$symbols"; then
        p+="language model symbols in $(basename "$b"); "
    fi
done
report 12 ml-confinement "$p"

# 13. One signer for the app and both services: all ad hoc, or all one certificate leaf with the
# designated requirement `identifier "<bundle id>" and certificate leaf = H"<sha1>"`. Release stays
# ad hoc until add-release-pipeline (add-dev-signing D8).
p=""
first=""
for b in "$APP" "$SPEECH" "$LLM"; do
    name=$(basename "$b")
    dr=$(codesign -d -r- "$b" 2>&1 | sed -n 's/^designated => //p')
    leaf=$(echo "$dr" | sed -nE 's/.*certificate leaf = H"([0-9A-Fa-f]{40})".*/\1/p')
    # Captured first: with pipefail, grep -q closing the pipe early can fail codesign with SIGPIPE.
    info=$(codesign -dv "$b" 2>&1)
    if echo "$info" | grep -qx 'Signature=adhoc'; then
        signer=adhoc
    elif [ -n "$leaf" ]; then
        signer=$(echo "$leaf" | tr 'A-F' 'a-f')
    else
        signer=unknown
    fi
    if [ "$signer" = unknown ]; then
        p+="$name signer unknown; "
        continue
    fi
    if [ -z "$first" ]; then
        first=$signer
    elif [ "$signer" != "$first" ]; then
        p+="$name signer $signer differs from $(basename "$APP") $first; "
    fi
    [ "$CONFIG" = Release ] && [ "$signer" != adhoc ] && p+="$name not ad hoc in Release; "
    if [ "$signer" != adhoc ]; then
        want="identifier \"$(plist "$b" CFBundleIdentifier)\" and certificate leaf = H\"$leaf\""
        [ "$dr" = "$want" ] || p+="$name requirement '$dr'; "
    fi
done
report 13 signing-identity "$p"

# 14. The microphone works under the Hardened Runtime: the signed entitlements hold audio-input and
# Info.plist explains the request (add-permissions-onboarding D17).
p=""
ents=$(codesign -d --entitlements :- "$APP" 2>/dev/null)
grep -qF 'com.apple.security.device.audio-input' <<< "$ents" || p+="entitlement com.apple.security.device.audio-input missing; "
[ -n "$(plist "$APP" NSMicrophoneUsageDescription)" ] || p+="NSMicrophoneUsageDescription empty; "
report 14 microphone "$p"

# 15. SQLCipher is linked statically into the app and into neither service (add-local-store D11). Debug symbols live
#     in <name>.debug.dylib, so each executable and that image are both read.
p="" app_open=0 app_key=0
DB_SYMBOLS='^_sqlite3_(open_v2|key(_v2)?|rekey(_v2)?)$'
for bundle in "$APP" "$SPEECH" "$LLM"; do
    main_image=$(executable "$bundle")
    debug_image="$main_image.debug.dylib"
    images=("$main_image")
    [ ! -e "$debug_image" ] || images+=("$debug_image")
    for b in "${images[@]}"; do
        relative=${b#"$APP"/}
        if [ ! -f "$b" ]; then
            p+="missing $relative; "
            continue
        fi
        if ! symbols=$(/usr/bin/nm -U -j "$b" 2>/dev/null); then
            p+="cannot read defined symbols in $relative; "
        else
            if [ "$bundle" = "$APP" ]; then
                if grep -qx '_sqlite3_open_v2' <<< "$symbols"; then app_open=1; fi
                if grep -qx '_sqlite3_key' <<< "$symbols"; then app_key=1; fi
            else
                defined=$(grep -E "$DB_SYMBOLS" <<< "$symbols" | tr '\n' ' ')
                [ -z "$defined" ] || p+="$relative defines ${defined% }; "
            fi
        fi
        if ! linked=$(/usr/bin/otool -L "$b" 2>/dev/null); then
            p+="cannot read library dependencies in $relative; "
        elif grep -qE 'libsqlite3|SQLCipher\.framework' <<< "$linked"; then
            p+="$relative links libsqlite3 or SQLCipher.framework; "
        fi
    done
done
[ "$app_open" = 1 ] || p+="no defined _sqlite3_open_v2 in app; "
[ "$app_key" = 1 ] || p+="no defined _sqlite3_key in app; "
if [ -n "$(find "$APP" -name 'SQLCipher.framework' -print 2>/dev/null)" ]; then
    p+="SQLCipher.framework in the bundle; "
fi
report 15 sqlcipher-binding "$p"

# 16. The bundled Privacy Policy and Terms match docs/legal byte for byte (add-app-settings), and the third-party
#     notices that About opens are the checked copy (add-release-pipeline D10).
p=""
for name in privacy terms; do
    found=$(find "$APP/Contents/Resources" -name "${name}.md" -print -quit)
    if [ -z "$found" ]; then
        p+="missing ${name}.md; "
    elif ! cmp -s "$found" "$ROOT/docs/legal/${name}.md"; then
        p+="${name}.md differs from docs/legal; "
    fi
done
cmp -s "$APP/Contents/Resources/ThirdPartyNotices.txt" "$ROOT/App/Resources/Legal/ThirdPartyNotices.txt" ||
    p+="ThirdPartyNotices.txt is missing or differs from App/Resources/Legal; "
report 16 legal "$p"

# 17. llama.cpp is CPU only and static in HaloSpeech (add-dictation-cleanup D6): no ggml Metal symbol in any
#     Mach-O, llama_process and ggml_init not defined in the app, its Debug dylib or HaloLLM, no shared ggml or
#     llama file anywhere, llama.cpp's MIT notice is in HaloSpeech's resources, and in Debug the Q4_K dot product
#     uses sdot (skipped when the symbol is stripped). The HaloSpeech image is chosen as check 15 chooses the app's.
p=""
cmp -s "$SPEECH/Contents/Resources/LICENSE" "$ROOT/Packages/HaloML/Vendor/LlamaCPU/LICENSE" \
    || p+="HaloSpeech lacks llama.cpp's LICENSE; "
while IFS= read -r -d '' f; do
    file -b "$f" 2>/dev/null | grep -q '^Mach-O' || continue
    if nm -j "$f" 2>/dev/null | grep -q 'ggml_metal'; then p+="ggml_metal symbol in ${f#"$APP"/}; "; fi
done < <(find "$APP" -type f -print0 2>/dev/null)
llama_bins=("$(executable "$APP")" "$(executable "$LLM")")
[ -f "$APP/Contents/MacOS/Halo.debug.dylib" ] && llama_bins+=("$APP/Contents/MacOS/Halo.debug.dylib")
for b in "${llama_bins[@]}"; do
    if [ ! -f "$b" ]; then
        p+="missing ${b#"$APP"/}; "
        continue
    fi
    defined=$(nm -U -j "$b" 2>/dev/null | grep -xE '_(llama_process|ggml_init)' | tr '\n' ' ' || true)
    [ -z "$defined" ] || p+="$(basename "$b") defines ${defined% }; "
done
for f in $(find "$APP" \( -name '*.so' -o -name 'libggml*' -o -name 'libllama*' \) 2>/dev/null); do
    p+="unexpected ${f#"$APP"/}; "
done
if [ "$CONFIG" = Debug ]; then
    speech_macho="$SPEECH/Contents/MacOS/HaloSpeech.debug.dylib"
    [ -f "$speech_macho" ] || speech_macho=$(executable "$SPEECH")
    if [ ! -f "$speech_macho" ]; then
        p+="missing HaloSpeech image; "
    elif nm -j "$speech_macho" 2>/dev/null | grep -qx '_ggml_vec_dot_q4_K_q8_K'; then
        sdot=$(xcrun objdump --disassemble-symbols=_ggml_vec_dot_q4_K_q8_K "$speech_macho" 2>/dev/null | grep -c sdot)
        [ "$sdot" -gt 0 ] || p+="_ggml_vec_dot_q4_K_q8_K has no sdot in $(basename "$speech_macho"); "
    fi
fi
report 17 llama-confinement "$p"

# 18. Meeting capture can ask for system audio and the calendar (add-meeting-capture D13), and the Calendar
#     section can read events (add-calendar-views D30): both usage strings are present and the signed
#     entitlements hold the calendar entitlement, which the Hardened Runtime requires for EventKit.
p=""
[ -n "$(plist "$APP" NSAudioCaptureUsageDescription)" ] || p+="NSAudioCaptureUsageDescription empty; "
[ -n "$(plist "$APP" NSCalendarsFullAccessUsageDescription)" ] || p+="NSCalendarsFullAccessUsageDescription empty; "
grep -qF 'com.apple.security.personal-information.calendars' <<< "$ents" || p+="entitlement com.apple.security.personal-information.calendars missing; "
report 18 meeting "$p"

# 19. Notes confinement (add-notes-editor D2): neither service carries swift-markdown
#     or HaloNotes symbols, and no image carries SymbolKit (a defensive clause: SwiftPM prunes swift-markdown's
#     plugin-only SymbolKit today). Symbols are captured before grep, so a closed pipe cannot hide a hit.
p=""
for b in "$(executable "$SPEECH")" "$(executable "$LLM")"; do
    if [ ! -f "$b" ]; then
        p+="missing $(basename "$b"); "
        continue
    fi
    syms=$(nm -j "$b" 2>/dev/null)
    grep -qE '8Markdown|9HaloNotes|SymbolKit' <<< "$syms" && p+="Markdown, HaloNotes or SymbolKit symbols in $(basename "$b"); "
done
app_images=("$(executable "$APP")")
[ -f "$APP/Contents/MacOS/Halo.debug.dylib" ] && app_images+=("$APP/Contents/MacOS/Halo.debug.dylib")
for b in "${app_images[@]}"; do
    [ -f "$b" ] || { p+="missing $(basename "$b"); "; continue; }
    syms=$(nm -j "$b" 2>/dev/null)
    grep -qF 'SymbolKit' <<< "$syms" && p+="SymbolKit symbols in $(basename "$b"); "
done
report 19 notesConfinement "$p"

exit "$failed"
