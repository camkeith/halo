# Tasks: add-design-contrast-check

Run from the repo root on `feature/add-design-contrast-check`. Here `check.py` means `Scripts/design-contrast/check.py`. Use `/usr/bin/python3 -I`. `Scripts/design-contrast/test_check.py` is the proposed standard-library harness; the named unittest classes below are its invocation contract. Synthetic fixture files are local to the checker or created in a temporary directory, never by editing either live source. Only the OpenSpec verification is run during proposal authoring; implementation boxes remain unchecked pending independent review.

## 1. Preflight

- [ ] 1.1 Review D1 to D5, the owner defaults and the standalone stop line with the design/QA owner. Record the review decision in `design.md`. Verify: `openspec validate add-design-contrast-check --strict` exits `0` and `git branch --show-current` prints `feature/add-design-contrast-check`.
- [ ] 1.2 Confirm the existing system interpreter and no added package/install requirement. Verify: `/usr/bin/python3 -I --version` reports a compatible system Python; `git diff --name-only c67bcb47a8115270aa48be6826f3e820b796836f -- Makefile Scripts/lint-guards.sh Scripts/gen-design.py .github/workflows` is empty.

## 2. Source parity and input validation

- [ ] 2.1 Create `check.py` and `test_check.py`; implement the CLI, consumed front-matter reader, JSON shape validation and alternate fixture paths (D1, D2). Verify: `/usr/bin/python3 -I Scripts/design-contrast/test_check.py InputTests` passes with valid comment/quote syntax and rejects missing front matter, malformed hex, duplicate keys, unknown pair references, non-finite numbers, and unreadable inputs with exit `2`.
- [ ] 2.2 Compare effective slots and named mappings (D2). Verify: `/usr/bin/python3 -I Scripts/design-contrast/test_check.py ParityTests` passes for matched mappings, case-only differences and HC fallback; isolated mismatched values, missing light or dark counterpart, and HC override drift exit `1` and name the token and slot. Include a prose-only `island-hull` case and a mismatched tint opacity case.

## 3. Coverage and measurements

- [ ] 3.1 Expand declared groups and enforce pair-level coverage (D3). Verify: `/usr/bin/python3 -I Scripts/design-contrast/test_check.py CoverageTests` passes for complete group and fill coverage, fails for a dropped pair despite its group still being present, a disallowed text use, and an uncovered component fill. Include the band A alias, restricted `allowedText` fills and fill-only inherited mappings.
- [ ] 3.2 Implement static sRGB contrast and Touchstone color limits (D3). Verify: `/usr/bin/python3 -I Scripts/design-contrast/test_check.py ContrastTests` passes reference vectors, including black on white `21:1`, equal colors `1:1`, floors inclusive, a below-floor value that would round up to the floor, HC-only failure, and synthetic above/below cases for chroma, gold bounds and warning distance.
- [ ] 3.3 Add fixed-dark notch groups, dial and ribbon rules, and modeled bar tint (D4). Verify: `/usr/bin/python3 -I Scripts/design-contrast/test_check.py ContextTests` passes fixed-dark routing for both system themes with and without HC, a dial step below `1.25:1`, ghost shadow between `1.75:1` and `3:1` and below `1.75:1`, processing shadow below `3:1`, the quantized alpha-over cases, and the bar's device-only reporting even when its proxy passes.

## 4. Standalone acceptance and handoff

- [ ] 4.1 Exercise the actual CLI on fixtures and document it in `Scripts/design-contrast/README.md` (D1, D5). Verify: `/usr/bin/python3 -I Scripts/design-contrast/test_check.py -v` passes, including `CLITests` for stable repeated output, unchanged input bytes, invocation from a different working directory, fixture success, parity failure and independent contrast failure with exact exits and diagnostics. The README lists the defaults, overrides, exit statuses and the limit of the bar proxy.
- [ ] 4.2 Run the standalone command on the working tree and record its exit, counts and complete findings in `design.md` under Measurement gates (D5). Verify: `/usr/bin/python3 -I Scripts/design-contrast/check.py; printf 'exit=%s\n' "$?"` reports a nonempty inventory and a verdict consistent with the findings. A baseline failure must stay visible, with its repair handed to the design owner, not waived or described as passing.
- [ ] 4.3 Verify the write boundary and provide evidence to the independent reviewer and integration lead. Verify: `git status --short --untracked-files=all` and `git diff --name-only c67bcb47a8115270aa48be6826f3e820b796836f` list only `Scripts/design-contrast/` and `openspec/changes/add-design-contrast-check/` paths in the isolated apply packet; `git diff --check c67bcb47a8115270aa48be6826f3e820b796836f` and `openspec validate add-design-contrast-check --strict` exit `0`. Hand off the root-doc status note and later lint wiring as described in Integration. No builds, GUI evidence, or CI result is a prerequisite for this standalone packet.
