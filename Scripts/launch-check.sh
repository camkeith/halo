#!/bin/bash
# Starts Halo once on a hosted Mac and reads its log: both services answer and the library opens, with no permission
# granted (support-macos-27-3 D8). A disk image is first checked as Gatekeeper checks a download, then installed.
# Only for GitHub's Macs: it opens the real library of the account that runs it.
# Usage: Scripts/launch-check.sh <Halo.app | Halo-<version>.dmg>
set -euo pipefail

die() { echo "launch-check: $*" >&2; exit 1; }

[ "${GITHUB_ACTIONS:-}" = true ] && [ "${RUNNER_ENVIRONMENT:-}" = github-hosted ] || die "runs only on a GitHub-hosted Mac"
[ $# -eq 1 ] && [ -e "$1" ] || die "usage: $0 <Halo.app | Halo-<version>.dmg>"
app=${1%/}
sw_vers -productVersion

# Gatekeeper's own answer names the source even where its enforcement is off.
notarized() { # path, spctl arguments
    local path=$1 answer
    shift
    xcrun stapler validate "$path"
    answer=$(spctl --assess -vv "$@" "$path" 2>&1) || { echo "$answer"; die "Gatekeeper rejects $path"; }
    echo "$answer"
    grep -qx 'source=Notarized Developer ID' <<<"$answer" || die "$path is not notarized"
}

if [[ $app == *.dmg ]]; then
    notarized "$app" --type open --context context:primary-signature
    mount=$(mktemp -d)
    hdiutil attach -nobrowse -readonly -mountpoint "$mount" "$app" >/dev/null
    ditto "$mount/Halo.app" /Applications/Halo.app
    hdiutil detach "$mount" >/dev/null
    app=/Applications/Halo.app
    codesign --verify --deep --strict "$app"
    notarized "$app" --type execute
fi

started=$(date '+%Y-%m-%d %H:%M:%S')
open "$app"
missing=
for _ in $(seq 60); do
    sleep 2
    log=$(log show --start "$started" --style compact \
        --predicate 'subsystem == "io.github.camkeith.halo" AND process == "Halo"')
    missing=
    for line in 'ping ok service=speech' 'ping ok service=llm' 'store opened'; do
        grep -qF "$line" <<<"$log" || missing+="$line; "
    done
    [ -n "$missing" ] || break
done
echo "$log"
[ -z "$missing" ] || die "not in the log after two minutes: $missing"
pid=$(pgrep -x Halo) || die "Halo is no longer running"
kill "$pid"
echo "ok launch-check"
