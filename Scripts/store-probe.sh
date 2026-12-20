#!/usr/bin/env bash
# Proves Markdown import and both exports in the sandboxed store edition (add-macos-testflight D9): opens the Debug
# store app on a synthetic folder, which grants it that folder, and checks the codes it writes. Needs a GUI session.
# Usage: Scripts/store-probe.sh <path to the AppStoreDebug Halo.app>
set -eu

app=$(cd "$1" && pwd)
id=$(plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist")
case "$id" in *.storedev) ;; *) echo "error: $id is not the store development app" >&2; exit 2 ;; esac
stamp=$(date +%Y%m%d%H%M%S)
folder="$PWD/build/store-probe/$stamp"
answer="$HOME/Library/Containers/$id/Data/tmp/store-probe-$stamp.json"

mkdir -p "$folder/Input/Sub"
printf '# One\n\nA link to [[Two]].\n' > "$folder/Input/One.md"
printf '# Two\n\nA second synthetic note.\n' > "$folder/Input/Sub/Two.md"

open -W -n -a "$app" "$folder" --args -HaloStoreProbe "$answer"
cat "$answer"
echo
/usr/bin/python3 -I - "$answer" "$folder" << 'EOF'
import json, pathlib, sys
answer = json.loads(pathlib.Path(sys.argv[1]).read_text())
folder = pathlib.Path(sys.argv[2])
expected = {"aboveGrant": "refused", "review": "review", "import": "completed notes=2",
            "protectedTop": "VaultPathError.protectedStorage", "protectedInside": "VaultPathError.protectedStorage"}
expected.update({f"{kind}{run}": "ok" for kind in ("obsidian", "obsidianHistory", "everything") for run in (1, 2)})
expected.update({name: "ok" for name in ("noteFile", "noteFileAgain", "noteFolder")})
wrong = {key: answer.get(key) for key, value in expected.items() if answer.get(key) != value}
notes = sorted(path.name for path in (folder / "Halo Notes").rglob("*.md"))
if not {"One.md", "Two.md"} <= set(notes):
    wrong["Halo Notes"] = notes
if not (folder / "Single.md").is_file() or len(list((folder / "Single").iterdir())) != 2:
    wrong["Single"] = "not written"
if not list((folder / "Halo Export").glob("*.jsonl")):
    wrong["Halo Export"] = "no JSONL"
print(f"FAIL store-probe: {wrong}" if wrong else "ok store-probe")
sys.exit(bool(wrong))
EOF
