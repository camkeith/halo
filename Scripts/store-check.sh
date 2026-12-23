#!/usr/bin/env bash
# Structural check of the sandboxed store edition (add-macos-testflight). One ok/FAIL line per check; exits 1 if any
# failed. Reads only. Usage: Scripts/store-check.sh <path to Halo.app>
# No pipefail: grep -q stops at its first match, so the writer dies of SIGPIPE and a found symbol would read as absent.
set -u

if [ $# -ne 1 ] || [ ! -d "$1" ]; then
    echo "usage: $0 <path to Halo.app>" >&2
    exit 2
fi
APP=${1%/}
SPEECH="$APP/Contents/XPCServices/HaloSpeech.xpc"
LLM="$APP/Contents/XPCServices/HaloLLM.xpc"
failed=0

report() { # report <name> <problem, empty when ok>
    if [ -z "$2" ]; then
        echo "ok $1"
    else
        echo "FAIL $1: ${2%; }"
        failed=1
    fi
}

plist() { plutil -extract "$2" raw "$1/Contents/Info.plist" 2> /dev/null; }
# The signed entitlements as "key" or "key=first array value" lines, sorted, so a comparison sees extra ones too.
entitlements() {
    codesign -d --entitlements - --xml "$1" 2> /dev/null | /usr/bin/python3 -I -c '
import plistlib, sys
for key, value in sorted(plistlib.loads(sys.stdin.buffer.read()).items()):
    key = key.removeprefix("com.apple.security.")
    print(key if value is True else key + "=" + (",".join(value) if isinstance(value, list) else str(value)))'
}

# 1. Each binary has its own valid signature from one team, with the hardened runtime.
p=""
team=$(codesign -dvv "$APP" 2>&1 | sed -n 's/^TeamIdentifier=//p')
case "$team" in "" | "not set") p+="Halo.app has no team; " ;; esac
for b in "$SPEECH" "$LLM" "$APP"; do
    codesign --verify --strict "$b" 2> /dev/null || p+="$(basename "$b") signature invalid; "
    info=$(codesign -dvv "$b" 2>&1)
    [[ "$info" == *"TeamIdentifier=$team"* ]] || p+="$(basename "$b") has another team; "
    [[ "$info" == *"(runtime)"* ]] || p+="$(basename "$b") lacks the hardened runtime; "
done
report signatures "$p"

# 2. The sandbox is on for all three, and each has exactly the entitlements it needs.
p=""
id=$(plist "$APP" CFBundleIdentifier)
shared="app-sandbox
application-groups=$team.$id"
app_only="device.audio-input
files.user-selected.read-write
network.client
personal-information.addressbook
personal-information.calendars"
# Xcode adds get-task-allow to a development build. Only the development id may carry it, wherever the app lies.
case "$id" in *.storedev) debug="get-task-allow" ;; *) debug="" ;; esac
# A distribution signature adds these two; they name the same team and app.
for b in "$APP" "$SPEECH" "$LLM"; do
    want=$shared
    [ "$b" = "$APP" ] && want+=$'\n'$app_only
    got=$(entitlements "$b" | grep -vE '^com\.apple\.(application-identifier|developer\.team-identifier)=')
    grep -qx app-sandbox <<< "$got" || p+="$(basename "$b") is not sandboxed; "
    [ -z "$debug" ] || got=$(grep -vx "$debug" <<< "$got")
    [ "$(sort <<< "$got")" = "$(sort <<< "$want")" ] \
        || p+="$(basename "$b") entitlements differ: $(diff <(sort <<< "$want") <(sort <<< "$got") | grep '^[<>]' | tr '\n' ' '); "
done
report sandbox "$p"

# 3. No Accessibility API, no updater, no tool launch path and no undocumented name in any Mach-O file, linked or
#    looked up by name. The files are exactly the app and its two services; the development build adds two from Xcode.
p=""
want="MacOS/Halo
XPCServices/HaloLLM.xpc/Contents/MacOS/HaloLLM
XPCServices/HaloSpeech.xpc/Contents/MacOS/HaloSpeech"
[ -z "$debug" ] || want+=$'\nMacOS/Halo.debug.dylib\nMacOS/__preview.dylib'
got=""
while IFS= read -r -d '' f; do
    file -b "$f" | grep -q Mach-O || continue
    name=${f#"$APP/Contents/"}
    got+="$name"$'\n'
    nm -u "$f" 2> /dev/null | grep -qE '_(AXUIElement|AXIsProcessTrusted|AXObserver|kAX)' && p+="$name links Accessibility; "
    strings -a "$f" | grep -qE 'AXUIElement|AXIsProcessTrusted|AXObserver|AXTrustedCheck' && p+="$name names Accessibility; "
    otool -L "$f" | grep -q Sparkle && p+="$name links Sparkle; "
    strings -a "$f" | grep -qE 'SPUUpdater|SPUStandardUpdater' && p+="$name names Sparkle; "
    strings -a "$f" | grep -q '/usr/bin/fdesetup' && p+="$name runs fdesetup; "
    strings -a "$f" | grep -qE 'responsibility_spawnattrs|/usr/bin/sandbox-exec' && p+="$name starts programs; "
    nm -u "$f" 2> /dev/null | grep -qE '_(CGS|SLS)[A-Z]' && p+="$name links a private window server symbol; "
    strings -a "$f" | grep -qE '^_?(CGS|SLS)[A-Z][a-z]' && p+="$name names a private window server symbol; "
    strings -a "$f" | grep -qE 'kCGSSession|AppleFnUsageType|screenIs(Unl|L)ocked|beginMenuTrackingNotification' \
        && p+="$name has an undocumented name; "
done < <(find "$APP" -type f -print0)
[ "$(sort <<< "${got%$'\n'}")" = "$(sort <<< "$want")" ] \
    || p+="Mach-O files differ: $(diff <(sort <<< "$want") <(sort <<< "${got%$'\n'}") | grep '^[<>]' | tr '\n' ' '); "
[ -z "$(find "$APP" -iname '*sparkle*' -print -quit)" ] || p+="Sparkle files in the bundle; "
[ -z "$(plist "$APP" SUFeedURL)" ] || p+="SUFeedURL in Info.plist; "
report no-accessibility-no-updater "$p"

# 4. Store metadata.
p=""
[ "$(plist "$APP" CFBundleDisplayName)" = Halo ] || p+="display name; "
[[ "$(plist "$APP" NSHumanReadableCopyright)" == *"CSK Venture Holdings, Inc."* ]] || p+="copyright; "
[ -n "$(plist "$APP" LSApplicationCategoryType)" ] || p+="category; "
privacy="$APP/Contents/Resources/PrivacyInfo.xcprivacy"
[ "$(plutil -extract NSPrivacyTracking raw "$privacy" 2> /dev/null)" = false ] || p+="privacy manifest tracking; "
[ "$(plutil -extract NSPrivacyCollectedDataTypes raw "$privacy" 2> /dev/null)" = 0 ] || p+="privacy manifest data types; "
missing=$(/usr/bin/python3 -I -c '
import plistlib, sys
types = plistlib.load(open(sys.argv[1], "rb")).get("NSPrivacyAccessedAPITypes", [])
given = {t["NSPrivacyAccessedAPIType"] for t in types if t.get("NSPrivacyAccessedAPITypeReasons")}
need = ["UserDefaults", "FileTimestamp", "DiskSpace", "SystemBootTime"]
print(" ".join(n for n in need if "NSPrivacyAccessedAPICategory" + n not in given))' "$privacy" 2> /dev/null \
    || echo unreadable)
[ -z "$missing" ] || p+="privacy manifest reasons: $missing; "
for key in Microphone AudioCapture Contacts CalendarsFullAccess; do
    [ -n "$(plist "$APP" "NS${key}UsageDescription")" ] || p+="NS${key}UsageDescription; "
done
minimum=$(plist "$APP" LSMinimumSystemVersion)
built=$(vtool -show-build "$APP/Contents/MacOS/Halo" 2> /dev/null | sed -n 's/^ *minos //p' | head -1)
[ -n "$minimum" ] && [ "$minimum" = "$built" ] || p+="minimum system ${minimum:-missing}, built for $built; "
# The owner answers the export question; a key here would answer it for them.
[ -z "$(plist "$APP" ITSAppUsesNonExemptEncryption)" ] || p+="ITSAppUsesNonExemptEncryption is set; "
for b in "$SPEECH" "$LLM"; do
    [[ "$(plist "$b" CFBundleIdentifier)" == "$id".* ]] || p+="$(basename "$b") id is outside $id; "
    [ "$(plist "$b" CFBundleVersion)" = "$(plist "$APP" CFBundleVersion)" ] || p+="$(basename "$b") build differs; "
done
report metadata "$p"

# 5. App Store Connect rejects a bundle with a quarantine attribute.
p=""
[ -z "$(find "$APP" -xattrname com.apple.quarantine -print -quit)" ] || p="quarantine attribute present"
report quarantine "$p"

exit "$failed"
