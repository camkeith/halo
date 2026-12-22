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
report releaseEntitlements "$(grep -HnF 'com.apple.security.cs.disable-library-validation' \
    App/Halo.entitlements AppStore/Halo.entitlements AppStore/Service.entitlements)"

# 5. Only HaloML depends on ML packages: no other manifest names them (mlx-swift, mlx-swift-lm,
#    FluidAudio, swift-transformers, swift-jinja), project.yml allows only Distribution's Sparkle URL, and no Swift
#    file outside Packages/HaloML imports them. The language model modules (MLXLLM, MLXLMCommon,
#    Tokenizers, Jinja) stay inside HaloLLMEngine and its tests (add-llm-service D2). The vendored
#    llama.cpp (add-dictation-cleanup D6) is named only by HaloML's manifest and its own, and only
#    HaloSpeechEngine and its tests import CLlama.
ML_IMPORTS='^[[:space:]]*(@[A-Za-z_]+[[:space:]]+)*((public|package|internal|fileprivate|private)[[:space:]]+)?import[[:space:]]+((class|struct|enum|protocol|func|var|let|typealias)[[:space:]]+)?(MLX[A-Za-z]*|FluidAudio)([.[:space:]]|$)'
LM_IMPORTS='^[[:space:]]*(@[A-Za-z_]+[[:space:]]+)*((public|package|internal|fileprivate|private)[[:space:]]+)?import[[:space:]]+((class|struct|enum|protocol|func|var|let|typealias)[[:space:]]+)?(MLXLLM|MLXLMCommon|Tokenizers|Jinja)([.[:space:]]|$)'
LLAMA_IMPORTS='^[[:space:]]*(@[A-Za-z_]+[[:space:]]+)*((public|package|internal|fileprivate|private)[[:space:]]+)?import[[:space:]]+((class|struct|enum|protocol|func|var|let|typealias)[[:space:]]+)?CLlama([.[:space:]]|$)'
report mlConfinement "$(
    grep -HniE 'mlx-swift|ml-explore|FluidAudio|swift-transformers|swift-jinja' Packages/*/Package.swift \
        | grep -v '^Packages/HaloML/Package.swift:'
    awk '
        /^[^[:space:]#]/ { p = ($0 ~ /^packages:/) }
        p && /^  [^[:space:]#]/ { sparkle = ($0 == "  Sparkle:") }
        p && /^[[:space:]]+(url|github):/ {
            if (!sparkle || $0 != "    url: https://github.com/sparkle-project/Sparkle") print FILENAME ":" FNR ":"
        }
    ' project.yml
    grep -rnE --include='*.swift' --exclude-dir=.build "$ML_IMPORTS" App Services AppTests Packages | grep -v '^Packages/HaloML/'
    grep -rnE --include='*.swift' --exclude-dir=.build "$LM_IMPORTS" App Services AppTests Packages \
        | grep -vE '^Packages/HaloML/(Sources/HaloLLMEngine|Tests/HaloLLMEngineTests)/'
    find Packages -name Package.swift \
        ! -path '*/.build/*' \
        ! -path 'Packages/HaloML/Package.swift' \
        ! -path 'Packages/HaloML/Vendor/LlamaCPU/Package.swift' \
        -exec grep -HniE 'LlamaCPU|CLlama' {} +
    grep -rnE --include='*.swift' --exclude-dir=.build "$LLAMA_IMPORTS" App Services AppTests Packages \
        | grep -vE '^Packages/HaloML/(Sources/HaloSpeechEngine|Tests/HaloSpeechEngineTests)/'
)"

# 6. Only the app downloads models (add-model-store design.md D1, D10): no manifest but HaloModels names
#    swift-huggingface, no Swift file outside Packages/HaloModels imports a HuggingFace module or
#    swift-transformers' Hub (linked into HaloLLM.xpc through Tokenizers, never called there; add-llm-service
#    D2), and no service imports HaloModels.
HUB_IMPORTS='^[[:space:]]*(@[A-Za-z_]+[[:space:]]+)*((public|package|internal|fileprivate|private)[[:space:]]+)?import[[:space:]]+((class|struct|enum|protocol|func|var|let|typealias)[[:space:]]+)?(HuggingFace[A-Za-z]*|Hub)([.[:space:]]|$)'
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

# 9. Only Halo.app links the store (add-local-store D11). The vendored GRDB fork and the static SQLCipher
#    package are the other manifests allowed to name GRDB or SQLCipher. The import patterns match guards 1, 5 and 6.
GRDB_IMPORTS='^[[:space:]]*(@[A-Za-z_]+[[:space:]]+)*((public|package|internal|fileprivate|private)[[:space:]]+)?import[[:space:]]+((class|struct|enum|protocol|func|var|let|typealias)[[:space:]]+)?GRDB([.[:space:]]|$)'
HALO_DATA_IMPORTS='^[[:space:]]*(@[A-Za-z_]+[[:space:]]+)*((public|package|internal|fileprivate|private)[[:space:]]+)?import[[:space:]]+((class|struct|enum|protocol|func|var|let|typealias)[[:space:]]+)?HaloData([.[:space:]]|$)'
report storeConfinement "$(
    find Packages -name Package.swift \
        ! -path '*/.build/*' \
        ! -path 'Packages/HaloData/Package.swift' \
        ! -path 'Packages/HaloData/Vendor/GRDB/Package.swift' \
        ! -path 'Packages/HaloData/Vendor/SQLCipher/Package.swift' \
        -exec grep -HniE 'GRDB|SQLCipher' {} +
    grep -rnE --include='*.swift' --exclude-dir=.build "$GRDB_IMPORTS" App Services AppTests Packages | grep -v '^Packages/HaloData/'
    grep -rnE --include='*.swift' --exclude-dir=.build "$HALO_DATA_IMPORTS" Services
    find App Services AppTests Packages \( -name '*.modulemap' -o -name '*.swift' -o -name 'Package.swift' \) \
        ! -path '*/.build/*' \
        ! -path '*/sqlite3.c' \
        -exec grep -HnE 'link "sqlite3"|-lsqlite3' {} +
    grep -rn --include='*.swift' 'usePassphrase' Packages/HaloData/Sources
)"

# 10. Input safety (add-dictation D3, D8, D18): no active event tap, no Chromium accessibility switch, no TCC reset
#     in shipping code, and no HID or session-level event posting outside the insbench harness (Halo posts to a
#     pid with CGEventPostToPid only). The one exception is KeyPoster.livePost under HALO_APP_STORE, whose paste gate
#     checks the frontmost app first (add-macos-testflight D3); Scripts/store-check.sh checks the built app.
report inputSafety "$(
    grep -rnE --include='*.swift' --exclude-dir=.build '\.defaultTap|AXManualAccessibility|AXEnhancedUserInterface|tccutil' \
        App Services Packages/*/Sources
    grep -rnE --include='*.swift' --exclude-dir=.build '\.post\(tap:|CGEventPost\(' App Services Packages/*/Sources \
        | grep -v '^Packages/HaloPlatform/Sources/insbench/' \
        | grep -vE '^Packages/HaloPlatform/Sources/HaloPlatform/Insertion/KeyPoster\.swift:[0-9]+: +event\.post\(tap: \.cgSessionEventTap\)$'
    grep -A1 -n '#if HALO_APP_STORE' Packages/HaloPlatform/Sources/HaloPlatform/Insertion/KeyPoster.swift \
        | grep -q 'event\.post(tap: \.cgSessionEventTap)' \
        || echo 'Packages/HaloPlatform/Sources/HaloPlatform/Insertion/KeyPoster.swift:1:'
)"

# 11. Only HaloPlatform reaches KeyboardShortcuts (add-dictation D2, D18): no Swift file outside
#     Packages/HaloPlatform/Sources/HaloPlatform imports it, and neither project.yml nor another manifest names it.
SHORTCUTS_IMPORTS='^[[:space:]]*(@[A-Za-z_]+[[:space:]]+)*((public|package|internal|fileprivate|private)[[:space:]]+)?import[[:space:]]+((class|struct|enum|protocol|func|var|let|typealias)[[:space:]]+)?KeyboardShortcuts([.[:space:]]|$)'
report shortcutsConfinement "$(
    grep -rnE --include='*.swift' --exclude-dir=.build "$SHORTCUTS_IMPORTS" App AppTests Services Packages \
        | grep -v '^Packages/HaloPlatform/Sources/HaloPlatform/'
    grep -HnF 'KeyboardShortcuts' project.yml Packages/*/Package.swift | grep -v '^Packages/HaloPlatform/Package.swift:'
)"

# 12. The Privacy Policy and Terms bundled in the app are byte copies of docs/legal (add-app-settings).
report legalCopies "$(
    for name in privacy terms; do
        copy="App/Resources/Legal/${name}.md"
        source="docs/legal/${name}.md"
        if [ ! -f "$copy" ] || [ ! -f "$source" ] || ! cmp -s "$copy" "$source"; then
            echo "${copy}:1:"
        fi
    done
)"

# 13. No installTap (add-capture-hub D3, D11): tap buffers are 100 to 400 ms, so only the legacy
#     MicrophoneCapture.swift (the paired baseline) may call installTap or installAudioTap.
report noInstallTap "$(
    find . \( -path ./build -o -path ./.spm -o -path ./.tools -o -name .build -o -name .git -o -name node_modules \) -prune \
        -o -name '*.swift' -type f ! -path ./Packages/HaloPlatform/Sources/HaloPlatform/MicrophoneCapture.swift -print0 \
        | xargs -0 grep -HnE 'install(Audio)?Tap\(' | sed 's|^\./||'
)"

# 15. Clock times follow the Mac (owner rule CLOCK TIMES): no hard-coded "HH:mm", "H:mm", "hh:mm" or "h:mm"
#     pattern and no two-digit or 24-hour hour field in App or HaloUI sources; times use a `jmm` template
#     (`LibraryFormat.clockTime`) or a locale-aware style. Durations are not clock times and are not matched.
#     Dates follow the Mac's locale too: no `dateFormat = "<literal>"` and no `VerbatimFormatStyle` there (use a
#     template, `Date.FormatStyle` or `LibraryFormat`).
report clockTimes "$(
    grep -rnE --include='*.swift' \
        -e '"([^"]*[^A-Za-z"])?(HH|hh|H|h):mm' -e 'hour(:[[:space:]]*|\([[:space:]]*)\.twoDigits' -e '\.twentyFourHour' \
        -e '\.dateFormat[[:space:]]*=[[:space:]]*"' -e 'VerbatimFormatStyle' \
        App Packages/HaloUI/Sources
)"

# 16. No destructive button in a system dialog (issues #119 and #177): its label measured 2.152:1 in Aqua and 2.833:1 in
#     Dark Aqua. A destructive confirmation uses HaloUI's HaloDestructiveConfirmation sheet. Each file is matched whole:
#     the dialog's parenthesized arguments, then its actions closure.
DIALOGS='\.(?:alert|confirmationDialog)\s*(\((?:[^()]++|(?1))*+\))\s*(\{(?:[^{}]++|(?2))*+\})'
report destructiveDialogs "$(DIALOGS="$DIALOGS" find App Packages/HaloUI/Sources Packages/HaloPlatform/Sources -name '*.swift' \
    -exec perl -0777 -ne 'while (/$ENV{DIALOGS}/g) { my ($at, $actions) = ($-[0], $2);
        print "$ARGV:", 1 + (substr($_, 0, $at) =~ tr/\n//), ":\n" if $actions =~ /\.destructive\b/ }' {} + \
    | sort -t: -k1,1 -k2,2n)"

# 14. No benchmark audio or Parquet in git, and the vendored leaderboard normalizer stays byte-identical to the
#     SHA-256 values in its NOTICE.md (add-asr-benchmarks D3, D6).
bench_vendor=Evals/asr-bench/vendor/open_asr_leaderboard
bench_tracked="$(git ls-files '*.wav' '*.flac' '*.mp3' '*.aiff' '*.parquet')"
bench_sha="$(
    for name in normalizer.py english_abbreviations.py; do
        pinned="$(sed -nE "s/^\| ${name} \| ([0-9a-f]{64}) \|$/\1/p" "$bench_vendor/NOTICE.md" 2>/dev/null)"
        actual="$(shasum -a 256 "$bench_vendor/$name" 2>/dev/null | cut -d' ' -f1)"
        if [ -z "$pinned" ] || [ "$actual" != "$pinned" ]; then
            echo "$bench_vendor/$name: SHA-256 ${actual:-missing}, NOTICE.md records ${pinned:-none}"
        fi
    done
)"
if [ -z "$bench_tracked$bench_sha" ]; then
    echo "ok benchData"
else
    [ -n "$bench_tracked" ] && while IFS= read -r file; do
        echo "FAIL benchData: $file is tracked; benchmark audio and Parquet stay out of git"
    done <<< "$bench_tracked"
    [ -n "$bench_sha" ] && while IFS= read -r line; do echo "FAIL benchData: $line"; done <<< "$bench_sha"
    failed=1
fi

# 17. Process taps stay in one file (add-meeting-capture D3): only the meeting's SystemAudioTap.swift may create a
#     process tap or an aggregate device. Comments count, so a disabled call cannot hide.
report tapConfinement "$(
    find . \( -path ./build -o -path ./.spm -o -path ./.tools -o -name .build -o -name .git -o -name node_modules \) -prune \
        -o -name '*.swift' -type f ! -path ./Packages/HaloPlatform/Sources/HaloPlatform/Meeting/SystemAudioTap.swift -print0 \
        | xargs -0 grep -HnE 'AudioHardwareCreate(ProcessTap|AggregateDevice)\(' | sed 's|^\./||'
)"

# 18. Meetings stay offline (add-meeting-capture D10, D21; add-meeting-speakers D3): no networking in the meeting or
#     always-on sources (add-always-on), the speaker separator and its alignment included, and nothing in HaloML calls
#     a FluidAudio loader that can download (the VAD and the diarizer load from a verified install only, the
#     diarizer's models through their memberwise initializer, never `OfflineDiarizerModels.load` or `prepareModels`).
report meetingOffline "$(
    find Packages/HaloPlatform/Sources/HaloPlatform/Meeting Packages/HaloPlatform/Sources/HaloPlatform/AlwaysOn \
        App/Meetings App/AlwaysOn Packages/HaloML/Sources/HaloSpeechEngine \
        \( -path 'Packages/HaloML/Sources/HaloSpeechEngine/*' ! -name 'Meeting*.swift' ! -name VoiceGate.swift \
        ! -name EchoRemoval.swift ! -name SpeakerSeparator.swift ! -name SpeakerAlignment.swift \) -prune \
        -o -name '*.swift' -type f -print0 2>/dev/null \
        | xargs -0 grep -HnE 'URLSession|import[[:space:]]+Network([.[:space:]]|$)|NWConnection|ModelHub'
    grep -rnE --include='*.swift' --exclude-dir=.build \
        'VadManager\(config:[^)]*modelDirectory|VadManager\(\)|DownloadUtils|OfflineDiarizerModels\.load|prepareModels' \
        Packages/HaloML/Sources
)"

# 19. Only the calendar backend imports EventKit (add-calendar-views D9, lint guard eventKitConfinement): one
#     CalendarStore owns the EKEventStore and every EventKit object, so no other file (HaloCore and HaloUI included)
#     may import EventKit. App/Meetings/CalendarLink.swift is allowed while it exists, because add-meeting-capture's
#     EventKitCalendar keeps its own store until add-calendar-links makes it a CalendarService client and removes
#     this exception.
report eventKitConfinement "$(
    find . \( -path ./build -o -path ./.spm -o -path ./.tools -o -name .build -o -name .git -o -name node_modules \) -prune \
        -o -name '*.swift' -type f ! -path ./App/Calendar/EventKitBackend.swift ! -path ./App/Meetings/CalendarLink.swift -print0 \
        | xargs -0 grep -HnE '^[[:space:]]*(@[A-Za-z_]+[[:space:]]+)*((public|package|internal|fileprivate|private)[[:space:]]+)?import[[:space:]]+((class|struct|enum|protocol|func|var|let|typealias)[[:space:]]+)?EventKit([.[:space:]]|$)' \
        | sed 's|^\./||'
)"

# 20. Notes confinement (add-notes-editor D2, D24; renumbered after the EventKit guard): only HaloNotes'
#     manifest names swift-markdown or swift-cmark, no Swift file outside Packages/HaloNotes imports Markdown (the import pattern
#     of guards 1, 5 and 6), no service imports HaloNotes, and no HaloLog.notes call interpolates a name from the
#     deny list (title, body, text, name, path, host, alias), so user text never reaches a log line.
MARKDOWN_IMPORTS='^[[:space:]]*(@[A-Za-z_]+[[:space:]]+)*((public|package|internal|fileprivate|private)[[:space:]]+)?import[[:space:]]+((class|struct|enum|protocol|func|var|let|typealias)[[:space:]]+)?Markdown([.[:space:]]|$)'
NOTES_IMPORTS='^[[:space:]]*(@[A-Za-z_]+[[:space:]]+)*((public|package|internal|fileprivate|private)[[:space:]]+)?import[[:space:]]+((class|struct|enum|protocol|func|var|let|typealias)[[:space:]]+)?HaloNotes([.[:space:]]|$)'
report notesConfinement "$(
    find Packages -name .build -prune -o -name Package.swift -type f ! -path Packages/HaloNotes/Package.swift -print0 \
        | xargs -0 grep -HniE 'swift-markdown|swift-cmark'
    grep -rnE --include='*.swift' --exclude-dir=.build "$MARKDOWN_IMPORTS" App Services AppTests Packages \
        | grep -v '^Packages/HaloNotes/'
    grep -rnE --include='*.swift' --exclude-dir=.build "$NOTES_IMPORTS" Services
    find App Services AppTests Packages -name .build -prune -o -name '*.swift' -type f -print0 \
        | xargs -0 perl -0777 -ne '
            while (/HaloLog\.notes\.\w+\s*(\((?:[^()]++|(?1))*\))/g) {
                my ($call, $at) = ($1, $-[0]);
                if ($call =~ /\\\(\s*(?:\w+\??\.)*(?:title|body|text|name|path|host|alias)(?![A-Za-z0-9_])/) {
                    print "$ARGV:", 1 + (substr($_, 0, $at) =~ tr/\n//), ":\n";
                }
            }'
)"

# 21. Every login keychain item is named through HaloEdition.keychainService, so the direct and store editions never
#     share one (add-macos-testflight D8). ShippingKeychainReader reads a provisioned access group instead.
report keychainNames "$(
    grep -rn --include='*.swift' --exclude-dir=.build 'kSecAttrService' App Services Packages/*/Sources \
        | grep -vE '^[^:]+:[0-9]+: *//' \
        | grep -v 'HaloEdition\.keychainService(' \
        | grep -v '^Packages/HaloData/Sources/HaloData/ShippingKeychainReader\.swift:'
)"

# 22. The vault sends nothing out (add-notes-vault D1, O7): App/Vault makes no request, loads nothing from an address
#     and opens no address, app, link, share sheet, web view or process. It names NSWorkspace only to show the owner's
#     own export in Finder and to hear the Mac wake; any other NSWorkspace line fails, so a call wrapped over two lines
#     is still found. An outbound action consults the shared Offline policy first and gets a named exception here in the
#     same change.
report noVaultOutbound "$(
    grep -rnE --include='*.swift' \
        'URLSession|URLRequest|import[[:space:]]+(Network|WebKit)([.[:space:]]|$)|NWConnection|NSWorkspace[^/]*\.open|openURL|LSOpen|WKWebView|NSSharingService|(^|[^A-Za-z])(Link|ShareLink|AsyncImage|WebView)\(|(^|[^A-Za-z])Process([^A-Za-z]|$)|(^|[^A-Za-z])[A-Z][A-Za-z]*\(contentsOf:' \
        App/Vault
    grep -rn --include='*.swift' 'NSWorkspace' App/Vault \
        | grep -vE 'NSWorkspace\.shared\.activateFileViewerSelecting\(|NSWorkspace\.didWakeNotification, center: NSWorkspace\.shared\.notificationCenter\)'
)"

# 23. Only a person starts Always-on (add-always-on D5; 22 belongs to add-notes-vault). Its turn-on and Resume, its
#     consent record, its recorder and voice detector, the standing microphone role and the two shortcut actions stay
#     in App/AlwaysOn, the app delegate that wires it and the Settings pane's model. Ask, the agent, Command Mode, App
#     Intents and launch arguments may name none of them, called or passed on as a function, and no App file runs a
#     recorded shortcut's handler itself. HaloPlatform defines them and tests drive them. Each file is matched whole,
#     so a call that swift-format wraps is still found.
STARTS='\b(?:turnOn|toggle|togglePause|resume)\s*\(\s*from:|\bcontroller(?:\(\))?[?!]?\s*\.(?:turnOn|resume|toggle|togglePause)\b'
STARTS+='|\bAlwaysOn(?:Controller|Wiring|Recorder|SpeechDetector)\b|\brole:\s*\.standing\b'
STARTS+='|\.(?:markRunning|recordConsent)\b|\bsetOn\s*\(\s*true\b'
STARTS+='|\bhandlers[?!]?\s*\.(?:handle|alwaysOn)\b'
STARTS+='|\b(?:handle|alwaysOn|shortcutPressed)\s*\(\s*(?:ShortcutAction)?\.(?:toggle|pause)AlwaysOn\b'
report alwaysOnStart "$(STARTS="$STARTS" find App Services Packages/*/Sources -name .build -prune -o -name '*.swift' -type f \
    ! -path 'App/AlwaysOn/*' ! -path App/AppDelegate.swift ! -path App/Settings/AlwaysOnSettingsModel.swift \
    ! -path 'Packages/HaloPlatform/Sources/*' \
    -exec perl -0777 -ne 'while (/$ENV{STARTS}/g) { print "$ARGV:", 1 + (substr($_, 0, $-[0]) =~ tr/\n//), ":\n" }' {} + \
    | sort -t: -k1,1 -k2,2n)"

# 24. The step of a tool call is set in one place (add-agent-tools D7, lint guard stepWriteConfinement): the task-local
#     `stepWrite` is named only where it is declared and set (AskStep.swift) and where the write hook reads it
#     (LocalStore.swift), so no other write can mark itself as Halo's. A write outside `write`'s transaction cannot be
#     marked, so the library's pool writes only in `write` (the hook itself), `writeWithoutStep` (its
#     `writeWithoutTransaction`, which refuses while a step is open), `truncateCheckpoint` (a WAL checkpoint, no rows)
#     and `publishVaultExport` (checks the export generation while files are renamed); `pool.write`,
#     `writeWithoutTransaction` and `barrierWriteWithoutTransaction` anywhere else bypass the hook. The shipping
#     snapshot's own queue is not the library's pool.
report stepWriteConfinement "$(
    grep -rnw --include='*.swift' --exclude-dir=.build 'stepWrite' App Services Packages AppTests Tools 2>/dev/null \
        | grep -v '^Packages/HaloData/Sources/HaloData/AskStep\.swift:' \
        | grep -v '^Packages/HaloData/Sources/HaloData/LocalStore\.swift:'
    grep -rn --include='*.swift' --exclude-dir=.build 'writeWithoutTransaction' Packages/HaloData/Sources 2>/dev/null \
        | grep -v '^Packages/HaloData/Sources/HaloData/LocalStore\.swift:.*pool\.writeWithoutTransaction(updates)' \
        | grep -v '^Packages/HaloData/Sources/HaloData/ShippingDatabaseSnapshot\.swift:.*queue\.writeWithoutTransaction'
    grep -rn --include='*.swift' --exclude-dir=.build --exclude-dir=Tests --exclude-dir=Vendor 'barrierWriteWithoutTransaction' App Packages \
        2>/dev/null \
        | grep -v '^Packages/HaloData/Sources/HaloData/LocalStore\.swift:[0-9]*:            return try await pool\.barrierWriteWithoutTransaction { db in$'
    grep -rnE --include='*.swift' --exclude-dir=.build --exclude-dir=Tests --exclude-dir=Vendor '\bpool[!?]?\.write\b' App Packages 2>/dev/null \
        | grep -v '^Packages/HaloData/Sources/HaloData/LocalStore\.swift:[0-9]*:        return try await pool\.write { db in$' \
        | grep -v '^Packages/HaloData/Sources/HaloData/VaultExportGeneration\.swift:[0-9]*:                try await pool\.write { db in$'
)"

exit $failed
