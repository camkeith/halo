#!/usr/bin/env bash
# Docs guard run by `make docs-check` (design.md D13). Prints a FAIL line per problem and exits 1
# if any; a missing README.md or CLAUDE.md is only a WARN. Usage: Scripts/docs-check.sh [root]
set -uo pipefail

ROOT=${1:-$(cd "$(dirname "$0")/.." && pwd)}
ROOT=${ROOT%/}
failed=0

fail() {
    echo "FAIL docs-check: $1"
    failed=1
}

# Words that follow "make" in ordinary prose and are never targets.
PROSE='^(a|an|any|each|every|it|no|one|sure|that|the|them|these|this|those|up)$'

# 1. Every `make <target>` mentioned in the docs is a target of the Makefile.
docs=()
for f in "$ROOT/README.md" "$ROOT/CLAUDE.md" "$ROOT"/Packages/*/CLAUDE.md; do
    [ -f "$f" ] && docs+=("$f")
done
for f in "${docs[@]+"${docs[@]}"}"; do
    for target in $(grep -oE '(^|[^A-Za-z0-9_-])make[[:space:]]+[a-z][a-z0-9-]*' "$f" \
        | sed -E 's/.*make[[:space:]]+//' | grep -vE "$PROSE" | sort -u); do
        if ! make -C "$ROOT" -n "$target" > /dev/null 2>&1; then
            fail "${f#"$ROOT"/} mentions make $target, which is not a make target"
        fi
    done
done

# 2. CLAUDE.md names every package, and every package has its own CLAUDE.md.
if [ -f "$ROOT/CLAUDE.md" ]; then
    for dir in "$ROOT"/Packages/*/; do
        [ -d "$dir" ] || continue
        name=$(basename "$dir")
        grep -qF "$name" "$ROOT/CLAUDE.md" || fail "CLAUDE.md does not name package $name"
        [ -f "$dir/CLAUDE.md" ] || fail "package $name has no CLAUDE.md"
    done
else
    echo "WARN docs-check: CLAUDE.md missing"
fi

# 3. README.md states the pinned Xcode version.
if [ -f "$ROOT/README.md" ]; then
    version=$(cat "$ROOT/.xcode-version")
    grep -qF "Xcode $version" "$ROOT/README.md" || fail "README.md does not mention Xcode $version"
else
    echo "WARN docs-check: README.md missing"
fi

[ $failed -eq 0 ] && echo "ok docs-check"
exit $failed
