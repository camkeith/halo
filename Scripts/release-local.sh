#!/bin/bash
# Signs a Release Halo.app with Developer ID, notarizes and staples it, then builds, signs, notarizes and staples a
# DMG. It publishes nothing: the only upload is to Apple's notary service. Run through `make release-local`.
#
# Usage: TEAM_ID=<team> SIGN_IDENTITY='Developer ID Application: <name> (<team>)' NOTARY_PROFILE=<profile> \
#            Scripts/release-local.sh <path to Release Halo.app> [output directory, default build/release-local]
#
# NOTARY_PROFILE names a `xcrun notarytool store-credentials` keychain profile; no secret is read, passed or printed
# here. Signing is inside-out with the Hardened Runtime and a secure timestamp, never `codesign --deep`.
set -euo pipefail

die() { echo "release-local: $*" >&2; exit 1; }
step() { echo "== $*"; }

[ $# -ge 1 ] && [ $# -le 2 ] || die "usage: $0 <Halo.app> [output directory]"
SOURCE_APP=${1%/}
OUT=${2:-build/release-local}
: "${TEAM_ID:?set TEAM_ID}" "${SIGN_IDENTITY:?set SIGN_IDENTITY}" "${NOTARY_PROFILE:?set NOTARY_PROFILE}"
ROOT=$(cd "$(dirname "$0")/.." && pwd)
APP_ENTITLEMENTS=$ROOT/App/Halo.entitlements
BUNDLE_ID=io.github.camkeith.halo

[[ $TEAM_ID =~ ^[A-Z0-9]{10}$ ]] || die "TEAM_ID must be ten uppercase letters or digits"
[[ $SIGN_IDENTITY == "Developer ID Application: "*"($TEAM_ID)" ]] ||
    die "SIGN_IDENTITY must be a Developer ID Application identity for team $TEAM_ID"
security find-identity -v -p codesigning | grep -qF "\"$SIGN_IDENTITY\"" ||
    die "signing identity not found in the keychain search list"
[ -d "$SOURCE_APP/Contents/XPCServices" ] || die "$SOURCE_APP is not a built Halo.app"
[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$SOURCE_APP/Contents/Info.plist")" = "$BUNDLE_ID" ] ||
    die "expected the Release bundle id $BUNDLE_ID (build with CONFIG=Release)"
# Lint guard 4 keeps this out of the file; check the file actually used, too.
if /usr/libexec/PlistBuddy -c 'Print :com.apple.security.cs.disable-library-validation' "$APP_ENTITLEMENTS" \
    >/dev/null 2>&1; then die "Release entitlements must not disable library validation"; fi

VERSION=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$SOURCE_APP/Contents/Info.plist")
BUILD=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$SOURCE_APP/Contents/Info.plist")
rm -rf "$OUT"
mkdir -p "$OUT/stage"
OUT=$(cd "$OUT" && pwd)
APP=$OUT/stage/Halo.app
DMG=$OUT/Halo-$VERSION.dmg
step "staging Halo $VERSION ($BUILD) in $OUT"
/usr/bin/ditto "$SOURCE_APP" "$APP"
# Extended attributes (Finder info, quarantine) break the signature seal.
/usr/bin/xattr -cr "$APP"

sign() { # path [entitlements]
    local args=(--force --sign "$SIGN_IDENTITY" --options runtime --timestamp)
    [ $# -eq 2 ] && args+=(--entitlements "$2")
    local output
    output=$(/usr/bin/codesign "${args[@]}" "$1" 2>&1) || { echo "$output" >&2; die "signing failed: ${1#"$OUT"/}"; }
    grep -v ': replacing existing signature$' <<<"$output" || true
}

# Inside-out: every loose Mach-O file, then nested bundles deepest first, then each XPC service, then the app.
step "signing inside-out"
nested=()
while IFS= read -r -d '' file; do
    case "$file" in "$APP/Contents/MacOS/Halo" | "$APP"/Contents/XPCServices/*.xpc/Contents/MacOS/*) continue ;; esac
    # A bundle's main executable is signed with its bundle below.
    if [[ $file == */Contents/MacOS/* ]] || [[ $file == *.framework/Versions/*/* && $file != */Resources/* ]]; then
        bundle=${file%%/Contents/MacOS/*}
        [[ $file == *.framework/* ]] && bundle=${file%%.framework/*}.framework
        nested+=("$bundle")
        continue
    fi
    if /usr/bin/file -b "$file" | grep -q '^Mach-O'; then sign "$file"; fi
done < <(find "$APP/Contents" -type f -print0)
while IFS= read -r -d '' bundle; do nested+=("$bundle"); done < <(
    find "$APP/Contents" \( -name '*.framework' -o -name '*.bundle' -o -name '*.app' -o -name '*.appex' \) \
        -type d -print0)
if [ ${#nested[@]} -gt 0 ]; then
    while IFS= read -r bundle; do
        # A plain resource bundle (no code, never signed by the build) is sealed by its parent instead.
        if [ -d "$bundle/Contents/MacOS" ] || [ -d "$bundle/Contents/_CodeSignature" ] ||
            [[ $bundle == *.framework ]]; then sign "$bundle"; fi
    done < <(printf '%s\n' "${nested[@]}" | sort -u | awk -F/ '{ print NF "\t" $0 }' | sort -rn | cut -f2-)
fi
services=()
for service in "$APP"/Contents/XPCServices/*.xpc; do
    # The services carry no entitlements in Release (project.yml); keep it that way.
    sign "$service"
    services+=("$service")
done
sign "$APP" "$APP_ENTITLEMENTS"

step "verifying signatures"
/usr/bin/codesign --verify --strict --deep --verbose=1 "$APP" 2>&1 | sed "s|$OUT/||"
requirement="anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] exists and \
certificate leaf[field.1.2.840.113635.100.6.1.13] exists and certificate leaf[subject.OU] = \"$TEAM_ID\""
forbidden='get-task-allow|com\.apple\.security\.cs\.(allow-jit|allow-unsigned-executable-memory|disable-library-validation|disable-executable-page-protection|allow-dyld-environment-variables)'
check_code() { # path expected-identifier
    local info entitlements
    /usr/bin/codesign --verify --strict -R="identifier \"$2\" and $requirement" "$1" ||
        die "${1#"$OUT"/}: not Developer ID from team $TEAM_ID as $2"
    info=$(/usr/bin/codesign -dv --verbose=4 "$1" 2>&1)
    grep -qx "TeamIdentifier=$TEAM_ID" <<<"$info" || die "${1#"$OUT"/}: team mismatch"
    grep -Eq '^CodeDirectory .*flags=0x[0-9a-f]+\([^)]*runtime' <<<"$info" || die "${1#"$OUT"/}: no Hardened Runtime"
    grep -q '^Timestamp=' <<<"$info" || die "${1#"$OUT"/}: no secure timestamp"
    entitlements=$(/usr/bin/codesign -d --entitlements - --xml "$1" 2>/dev/null || true)
    if grep -Eq "<key>($forbidden)</key>" <<<"$entitlements"; then die "${1#"$OUT"/}: forbidden entitlement"; fi
    echo "ok ${1#"$OUT"/}: $2 team=$TEAM_ID runtime timestamp"
}
check_code "$APP" "$BUNDLE_ID"
/usr/bin/codesign -d --entitlements - --xml "$APP" 2>/dev/null |
    grep -q '<key>com.apple.security.device.audio-input</key><true/>' || die "Halo.app: missing audio-input entitlement"
for service in "${services[@]}"; do
    check_code "$service" "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$service/Contents/Info.plist")"
done

notarize() { # artifact name
    local result="$OUT/$2-notary.json" log="$OUT/$2-notary-log.json" id status
    step "notarizing $2 (waits for Apple)"
    # The keychain profile holds the credentials; notarytool prints no secret in JSON mode.
    xcrun notarytool submit "$1" --keychain-profile "$NOTARY_PROFILE" --wait --timeout 60m \
        --output-format json >"$result" || true
    id=$(/usr/bin/plutil -extract id raw -o - "$result" 2>/dev/null || true)
    status=$(/usr/bin/plutil -extract status raw -o - "$result" 2>/dev/null || true)
    echo "$2 submission=${id:-none} status=${status:-unknown}"
    [ -n "$id" ] || die "$2: no notary submission id (see $result)"
    xcrun notarytool log "$id" --keychain-profile "$NOTARY_PROFILE" "$log" >/dev/null ||
        echo "warning: could not fetch the notary log for $id" >&2
    [ "$status" = Accepted ] || die "$2: notarization $status; log at $log"
    if [ -f "$log" ]; then
        echo "$2 notary log: $log (issues: $(/usr/bin/python3 -I -c \
            'import json, sys; print(len(json.load(open(sys.argv[1])).get("issues") or []))' "$log"))"
    fi
}

/usr/bin/ditto -c -k --keepParent "$APP" "$OUT/Halo-app.zip"
notarize "$OUT/Halo-app.zip" app
rm -f "$OUT/Halo-app.zip"
step "stapling the app"
xcrun stapler staple -q "$APP"
xcrun stapler validate -q "$APP"

step "building $(basename "$DMG")"
mkdir "$OUT/dmg"
/usr/bin/ditto "$APP" "$OUT/dmg/Halo.app"
ln -s /Applications "$OUT/dmg/Applications"
/usr/bin/hdiutil create -quiet -volname Halo -srcfolder "$OUT/dmg" -format UDZO -fs HFS+ -ov "$DMG"
rm -rf "$OUT/dmg"
/usr/bin/codesign --force --sign "$SIGN_IDENTITY" --timestamp "$DMG"
/usr/bin/codesign --verify --strict -R="$requirement" "$DMG" || die "DMG: not Developer ID from team $TEAM_ID"
notarize "$DMG" dmg
step "stapling the DMG"
xcrun stapler staple -q "$DMG"
xcrun stapler validate -q "$DMG"
/usr/bin/hdiutil verify -quiet "$DMG"

step "Gatekeeper assessment"
/usr/sbin/spctl -a -vvv -t exec "$APP" 2>&1 | sed "s|$OUT/||"
/usr/sbin/spctl -a -vvv -t open --context context:primary-signature "$DMG" 2>&1 | sed "s|$OUT/||"
# Let hdiutil pick the mount point; a -mountpoint under build/ failed with Permission denied.
mount=$(/usr/bin/hdiutil attach -readonly -nobrowse -noautoopen -plist "$DMG" | /usr/bin/python3 -I -c \
    'import plistlib, sys; print(*[e["mount-point"] for e in plistlib.loads(sys.stdin.buffer.read())["system-entities"] if "mount-point" in e])')
[ -d "$mount" ] || die "DMG: could not mount it"
# Gatekeeper or Spotlight may still hold the fresh volume; force after one try.
detach() { /usr/bin/hdiutil detach -quiet "$mount" || { sleep 5; /usr/bin/hdiutil detach -quiet -force "$mount"; }; }
trap detach EXIT
[ "$(readlink "$mount/Applications")" = /Applications ] || die "DMG: missing the /Applications link"
xcrun stapler validate -q "$mount/Halo.app"
/usr/sbin/spctl -a -t exec "$mount/Halo.app" || die "DMG: the mounted app fails Gatekeeper"
echo "ok mounted DMG: Halo.app stapled and accepted"
echo "release-local: done: $DMG ($(shasum -a 256 "$DMG" | cut -d' ' -f1))"
