# Touchstone contrast checker

`check.py` is an offline, read-only check of the Touchstone color sources. It uses system Python and the standard library. No app build, package install or network access is needed. It compares the colors in the initial `DESIGN.md` front matter with `Design/System/tokens.json` (same-named slots plus the mapped mirrors: band A, the logo ramp, the icon grounds, the graph bands, the matte stops, the named button states and the floating-bar tint opacity), and checks declared contrast and color limits using the JSON values. It does not check full YAML or non-color parity, or rewrite either source. `make lint` runs it, so CI fails when a palette or front-matter change breaks it.

## Run it

Set `HALO_REPO` to the absolute path of your Halo checkout. From another directory, run the first example to check the checkout's inputs. For the override examples, put the named fixture files under `fixtures/` in your current directory. Relative overrides are resolved from that directory; absolute overrides also work. Each flag leaves the other input at its default.

```sh
/usr/bin/python3 -I -S "$HALO_REPO/Scripts/design-contrast/check.py"
/usr/bin/python3 -I -S "$HALO_REPO/Scripts/design-contrast/check.py" --design fixtures/alternate-design.md
/usr/bin/python3 -I -S "$HALO_REPO/Scripts/design-contrast/check.py" --tokens fixtures/alternate-tokens.json
/usr/bin/python3 -I -S "$HALO_REPO/Scripts/design-contrast/check.py" --design fixtures/alternate-design.md --tokens fixtures/alternate-tokens.json
```

Defaults are `DESIGN.md` and `Design/System/tokens.json` in the checkout containing `check.py`, not in the current directory. The checker writes summaries to stdout and diagnostics to stderr.

| Exit | Meaning |
| --- | --- |
| `0` | All required hard checks ran and passed. |
| `1` | Inputs are readable and structurally valid, but the check found drift, missing coverage, a policy violation or a failed measurement. |
| `2` | Invalid arguments or unreadable or structurally invalid input. Independently evaluable findings can still be reported; invalid input takes precedence. |

## Adding a color use

A new shared color, a new component color field or a changed reference needs a classification in `check.py` (`COLOR_CLASSIFICATIONS`, `COMPONENT_USES`) and its pairs declared in `contrastTests`. A new color in `tokens.json` also needs its `DESIGN.md` front-matter counterparts (`name`, `name-dark`, and `name-hc` or `name-hc-dark` when it has a high-contrast value), or the check reports `missing-counterpart`. A text fill whose foregrounds are not in the component itself lists them in `FILL_TEXT`. Floating-bar labels and notices may use only `ink` and `ink-2` on `bar-tint`.

A pair group in `contrastTests` is named `<stem>_<floor>`, for example `text_on_note_fills_4.5`. Its stem must be a key of `GROUP_POLICIES` in `check.py`, which gives the group's role (`text` or `nontext`) and appearance policy (`ordinary` measures light, dark, lightHC and darkHC; `fixed-dark` measures dark and darkHC only). Add an ordinary stem to `ORDINARY_TEXT` or `ORDINARY_NONTEXT`, and a fixed-dark one to `GROUP_POLICIES` directly. A group whose stem is not there stops the check with exit 2 (`invalid-shape: ... unknown contrast group`), so the classification, the counterparts, the group and its stem land in the same change.

## What the numbers do not prove

Notch ribbon results are token models, not renderer evidence. The floating-bar proxy models the tint over black, white and flat mid-gray and is advisory; the gray sample is not a photo. These values do not measure native glass or its fallback paths, and no proxy result proves rendered contrast. Glass and real backdrops remain device-only checks, across light and dark themes and Reduce Transparency and Increase Contrast settings. The checker is not evidence of app-wide WCAG conformance.

## Tests

From the checkout root, run `make design-contrast-check` (CI runs it), or `/usr/bin/python3 -I Scripts/design-contrast/test_check.py -v`. `CLITests` runs the examples against a temporary fixture tree from another working directory. It compares direct exit statuses and raw stdout and stderr on repeat runs, and checks the observed tree's inventory and file bytes before and after. This does not monitor writes outside the fixture tree.
