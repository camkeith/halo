"""Check that named test suites ran and passed in an xcresult (add-library-views task 1.3).

usage: python3 -I Scripts/xcresult-suites.py [--no-skips] <tests.json> <Suite> [<Suite> ...]

<tests.json> is the output of `xcrun xcresulttool get test-results tests --path <bundle>`.
A suite matches a `Test Suite` node by its name or by the last component of its
nodeIdentifierURL. Exits 1 unless every named suite exists and every matching node has
result `Passed`; with --no-skips, also exits 1 when any node under a named suite is
`Skipped`. Prints one `FAIL xcresult-suites: ...` line per problem, or `ok xcresult-suites`.
Stdlib only.
"""
from __future__ import annotations

import json
import sys


def suite_nodes(nodes, name):
    """Yield every Test Suite node, at any depth, whose name or identifier tail is name."""
    for node in nodes:
        if node.get("nodeType") == "Test Suite":
            tail = node.get("nodeIdentifierURL", "").rstrip("/").rsplit("/", 1)[-1]
            if node.get("name") == name or tail == name:
                yield node
        yield from suite_nodes(node.get("children", []), name)


def skipped_names(node):
    """Return the names of nodes under node whose result is Skipped."""
    found = []
    for child in node.get("children", []):
        if child.get("result") == "Skipped":
            found.append(child.get("name", "?"))
        found.extend(skipped_names(child))
    return found


def main(argv):
    no_skips = "--no-skips" in argv
    args = [a for a in argv if a != "--no-skips"]
    if len(args) < 2:
        print(__doc__.strip().splitlines()[2], file=sys.stderr)
        return 2
    with open(args[0], encoding="utf-8") as handle:
        roots = json.load(handle).get("testNodes", [])
    problems = []
    for name in args[1:]:
        matches = list(suite_nodes(roots, name))
        if not matches:
            problems.append(f"{name}: missing")
            continue
        for node in matches:
            if node.get("result") != "Passed":
                problems.append(f"{name}: result {node.get('result')}")
            if no_skips:
                for skipped in skipped_names(node):
                    problems.append(f"{name}: skipped {skipped}")
    for problem in problems:
        print(f"FAIL xcresult-suites: {problem}")
    if problems:
        return 1
    print("ok xcresult-suites")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
