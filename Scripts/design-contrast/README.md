# Touchstone contrast checker

`check.py` is an offline, read-only check of the Touchstone color sources. It uses system Python and the standard library. No app build, package install or network access is needed. It compares mapped color slots in the initial `DESIGN.md` front matter with JSON, and checks declared contrast and color limits using the JSON values. It does not check full YAML or non-color parity, or rewrite either source.

## Run it

Set `HALO_REPO` to the absolute path of your Halo checkout. From another directory, run the first example to check the checkout's inputs. For the override examples, put the named fixture files under `fixtures/` in your current directory. Relative overrides are resolved from that directory; absolute overrides also work. Each flag leaves the other input at its default.

```sh
/usr/bin/python3 -I -S "$HALO_REPO/Scripts/design-contrast/check.py"
/usr/bin/python3 -I -S "$HALO_REPO/Scripts/design-contrast/check.py" --design fixtures/alternate-design.md
/usr/bin/python3 -I -S "$HALO_REPO/Scripts/design-contrast/check.py" --tokens fixtures/alternate-tokens.json
/usr/bin/python3 -I -S "$HALO_REPO/Scripts/design-contrast/check.py" --design fixtures/alternate-design.md --tokens fixtures/alternate-tokens.json
```

Defaults are `DESIGN.md` and `Design/System/tokens.json` in the checkout containing `check.py`, not in the current directory. The checker writes summaries to stdout and diagnostics to stderr.

| Exit | Meaning for an audit |
| --- | --- |
| `0` | All required hard checks ran and passed. |
| `1` | Inputs are readable and structurally valid, but the audit found drift, missing coverage, a failed check or a pending required check. |
| `2` | Invalid arguments or unreadable or structurally invalid input. Independently evaluable findings can still be reported; invalid input takes precedence. |

The current implementation reports `checks-pending` and cannot return a clean audit while the O2 mapping scope, composer coverage and O3 bar policy are unresolved. Exit `1` is not a pass or signoff, even when measured pairs pass.

## What the numbers do not prove

Notch ribbon results are token models, not renderer evidence. The floating-bar proxy models tint over black, white and flat mid-gray; the gray sample is not a photo. These values do not measure native glass or its fallback paths, and no proxy result proves rendered contrast. Glass and real backdrops remain device-only checks, including across light and dark themes and Reduce Transparency and Increase Contrast settings. The checker is not evidence of app-wide WCAG conformance and is not wired into shared lint or CI by this change.

## Tests

From the checkout root, run `/usr/bin/python3 -I Scripts/design-contrast/test_check.py -v`. `CLITests` runs the examples against a temporary fixture tree from another working directory. It compares direct exit statuses and raw stdout and stderr on repeat runs, and checks the observed tree's inventory and file bytes before and after. This does not monitor writes outside the fixture tree.
