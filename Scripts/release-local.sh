#!/bin/bash
# Signs a Release Halo.app with Developer ID, then hands it to Scripts/release_package.py, which notarizes and staples
# the app and builds, signs, notarizes and staples the DMG (add-release-pipeline D10: this is the only Developer ID
# signing code, that is the only notarization code). It publishes nothing: the only upload is to Apple's notary
# service. Run through `make release-local`.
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
mkdir -p "$(dirname "$OUT")"
mkdir -m 700 "$OUT" # packaging requires a private directory
OUT=$(cd "$OUT" && pwd -P)
APP=$OUT/Halo.app
# Before signing, so a missing license stops the run early. The app carries these notices and so does the image.
NOTICES_LANE=Release NOTICES_OUT=$OUT/ThirdPartyNotices.txt \
    /usr/bin/python3 -I -B "$ROOT/Scripts/release_rehearsal.py" release-notices
cmp -s "$OUT/ThirdPartyNotices.txt" "$SOURCE_APP/Contents/Resources/ThirdPartyNotices.txt" ||
    die "Halo.app's third-party notices are missing or stale; run make notices, commit the file and build again"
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
for service in "$APP"/Contents/XPCServices/*.xpc; do
    # The services carry no entitlements in Release (project.yml); keep it that way.
    sign "$service"
done
sign "$APP" "$APP_ENTITLEMENTS"

# Everything after signing is the release pipeline's own code: signature and layout checks, notarization, stapling, the
# DMG and its mounted readback. If it stops after Apple accepted a submission, run this command again by itself (same
# four variables): it resumes in this directory, while `make release-local` starts over.
step "verifying, notarizing and packaging (waits for Apple)"
RELEASE_DIR=$OUT DMG_SIGN_IDENTITY=$SIGN_IDENTITY TEAM_ID=$TEAM_ID NOTARY_PROFILE=$NOTARY_PROFILE \
    /usr/bin/python3 -I -B "$ROOT/Scripts/release_package.py" release-local
