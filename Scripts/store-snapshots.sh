#!/usr/bin/env bash
# Renders the store edition's registered windows and copies the PNGs to build/store-snapshots. The sandboxed app can
# write only in its own container, so each run gets a new folder there. Usage: Scripts/store-snapshots.sh <app> [prefixes]
set -euo pipefail

cd "$(dirname "$0")/.."
app=$1
only=${2:-}
id=$(plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist")
shots="$HOME/Library/Containers/$id/Data/tmp/snapshots-$(date +%H%M%S)"
log="$PWD/build/store-snapshots.log"

arguments=(-HaloSnapshotWindows "$shots")
if [ -n "$only" ]; then arguments+=(-HaloSnapshotOnly "$only"); fi
rm -f "$log"  # open appends, and an old "snapshot done" would pass a failed run
/usr/bin/lockf -k /tmp/halo-snapshots.lock open -W -n "$app" --stdout "$log" --args "${arguments[@]}"
ditto "$shots" build/store-snapshots
if ! grep -qx 'snapshot done' "$log"; then
    tail -5 "$log" >&2
    exit 1
fi
