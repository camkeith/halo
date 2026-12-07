# Design: add-license

## Context

- **Owner decision (2026-12-07).** The owner asked "shouldn't the license for this be apache 2.0? e.g., people can use it for free but enterprieses need a license?", was shown Apache 2.0, PolyForm Noncommercial, AGPL plus commercial, and PolyForm Small Business, chose PolyForm Small Business with a separate commercial license for larger organizations, and said "sure and update all docs affected by this change". Apache 2.0 was set aside because it lets any enterprise use Halo free, which is the opposite of the stated goal.
- **Synthesis.** Section 11 records "LICENSE: none chosen; all rights reserved until the owner decides". Section 9 risk R20 ("No LICENSE in a public repository") names it an owner decision. Section 10 change 24 (`add-release-pipeline`) lists "LICENSE file" in its scope and "LICENSE choice" as a blocker; that change has not been proposed yet (no `openspec/changes/add-release-pipeline/`). R13 lists the model license duties (CC-BY attribution, the s1-mini naming clause) that About already meets.
- **Repository today (develop at `f5c4f01`).** No LICENSE. README.md "License": "No license has been chosen yet, so all rights are reserved for now." `docs/legal/terms.md` "Permission to use the app": a personal permission for the app, then "Until a license file is published in that repository, no license to the source code is granted…". Settings › About (`AboutSettingsView`, `AboutPaneBuilder`, `AboutHost`) shows the version, the thick mark, Privacy Policy and Terms (in Halo), "View source on GitHub" and "Open Halo issues" (`BrowserButton`), the model credits from `ModelRegistry` and a fixed `software` list. The website footer says "Source on GitHub" and credits the OFL fonts; `Scripts/site-check.py` rule 7 bans the phrase "open source" in every site source and in `docs/legal/*.md`.
- **GitHub.** `camkeith/halo` is public, its default branch is `main`, and `main` holds only the initial commit (310 commits behind `develop` on 2026-12-07); the GitHub license API reports no license.

## Goals and non-goals

Goals: a correct LICENSE, one plain-words licensing page, a contribution rule, and every document, screen and page that speaks about licensing made true in the same change. Non-goals: the commercial agreement, the CLA text, bundled third-party notice files (change 24), trademark terms, any behavior change.

## Decisions

### D1. PolyForm Small Business 1.0.0 for Halo's own code, plus a commercial option

The license covers everything in the repository that Halo's authors wrote, including the app, the services, the packages, scripts, docs and the website sources. Files that came from others (D7's list) keep their own licenses, and their license files already travel with them (`Vendor/*/LICENSE*`, the OFL files). Larger organizations get a separate commercial license from the owner on request; its terms are not part of this change.

### D2. LICENSE is the official plain text, unmodified, then the Required Notice

Source: `https://polyformproject.org/licenses/small-business/1.0.0.txt`, the "Official Plain Text" download linked from the license page `https://polyformproject.org/licenses/small-business/1.0.0`. Retrieved 2026-12-07: HTTP 200, `text/plain; charset=utf-8`, 4,389 bytes, 121 lines, UTF-8 (it contains one en dash in "1982–1984"), ending in a newline, SHA-256 `2f81e317d36f83a199c9fa10bcb250775fd90510303eaeb15aac2d8f0c1fc2d6`. Cross-checks the same day: its words are identical (whitespace-normalized diff) to `PolyForm-Small-Business-1.0.0.md` on the default branch `1.0.0` of `github.com/polyformproject/polyform-licenses` (commit `a2316cfa35d3947fdc5af4bcc1f321662bfd79d8`, file SHA-256 `03eea824bff13316b767424b3e8f49538b46e52d897aecc87d6344343364aa56`, which wraps lines differently) and to the HTML page's text. The first line is "# PolyForm Small Business License 1.0.0".

`LICENSE` = those 4,389 bytes, then one empty line, then exactly:

```
Required Notice: Copyright 2026 camkeith (https://github.com/camkeith)
```

followed by a newline. The license's Notices section defines plain-text lines beginning `Required Notice:` that the licensor provides with the software and that redistributors must pass on; its example is `Required Notice: Copyright Yoyodyne, Inc. (http://example.com)`. The licensor is named by the public GitHub account, with no personal name, email or address (owner instruction; the Terms already publish as "the Halo project" with no personal details). Appending after the text, not before, keeps the license bytes a verifiable prefix: `head -c 4389 LICENSE | shasum -a 256` must print the pinned hash. The implementer downloads the file; nobody types the license from memory.

Rejected: the Markdown file from the GitHub repository (it carries Markdown link syntax and different wrapping; the `.txt` is the one the project labels official plain text); a separate NOTICE file (one more file for one line; the license allows the line anywhere it is "provided with the software").

### D3. LICENSING.md at the root, not a README section

A file has a stable URL that About, the website and the Terms can link to, and README.md stays short (its License section becomes three sentences and links). Contents, in plain words, each a short section:

1. **Halo's license.** PolyForm Small Business License 1.0.0, link to `LICENSE`. Halo is source-available: you can read, build and change the code under the license, but it is not open source, because the license limits who may use it free.
2. **Free use.** (a) Individuals using Halo for their own personal use, not for the benefit of a business or other organization, under the permission in the Terms of Service (D5). (b) Use for the benefit of a company that qualifies under the license. Quote the license's Small Business section exactly: "Use of the software for the benefit of your company is use for a permitted purpose if your company has fewer than 100 total individuals working as employees and independent contractors, and less than 1,000,000 USD (2019) total revenue in the prior tax year." State that the license adjusts the revenue figure for inflation by the US consumer price index, and that "your company" includes a sole proprietorship and every organization that controls it, is controlled by it, or is under common control with it (quote the definition). The definition, quoted from the license (it is wrapped over several lines in `LICENSE`; quote it on one line): "**Your company** is any legal entity, sole proprietorship, or other kind of organization that you work for, plus all organizations that have control over, are under the control of, or are under common control with that organization." Do not compute today's inflation-adjusted figure (that would be advice on the license's arithmetic). Then a short **Common cases** list, marked as part of the draft for counsel review and checked against the quoted text:
   - Personal notes, messages and writing for yourself: free, under the Terms' personal permission (D5).
   - A freelancer or sole proprietor: free while the sole proprietorship (with any organization it controls or is controlled by) is under both thresholds.
   - A work task for an organization at or over either threshold (100 or more people, or the revenue figure), including a nonprofit, school or government body: needs a commercial license, even on your own Mac, because the license looks at the organization you work for and the Terms' personal permission excludes use for its benefit.
3. **Commercial license.** Any company that does not qualify needs a commercial license before using Halo for its benefit. How to ask: open an issue on `https://github.com/camkeith/halo/issues` titled "Commercial license request" that says only "please contact me". Issues are public, so it carries no company name, size, revenue or other details; the owner replies there with a private way to continue. This holds until the owner publishes a contact address.
4. **Contributions.** Pull requests are accepted only under a contributor license agreement the owner provides (it lets the owner offer the commercial license over contributed code); until then, issues only. Link `CONTRIBUTING.md`.
5. **Third-party components.** They keep their own licenses; the table of D7, each row with component, pinned version, license and where its license text lives. The models are downloaded on first run, never in the repository, and About shows their attribution. One sentence says that code nested inside a listed component is covered by that component's own notices (FluidAudio's `ThirdPartyLicenses/`, mlx-swift's `ACKNOWLEDGMENTS.md`), and that build-only tools and consolidated notices come with the release pipeline (change 24).
6. **Not legal advice.** "This summary is a draft for counsel review, not legal advice; the license text controls." (Worded so that "license" and "pending" never share a line, which keeps the task 6.6 sweep exact.)

### D4. CONTRIBUTING.md

Three short paragraphs: issues are welcome on `https://github.com/camkeith/halo/issues` (bugs, ideas, and commercial license requests in the form of D3 item 3; public, so no private information); pull requests are not accepted until the owner publishes a contributor license agreement, and one opened before then is closed with a pointer to the issue tracker; what a future CLA covers in one sentence (a license grant broad enough for the owner to offer Halo under both the PolyForm license and commercial licenses). Link LICENSING.md. Nothing else: build steps stay in README.md and the rules in CLAUDE.md.

### D5. Terms of Service: name the license, keep personal use free

PolyForm Small Business makes use "for the benefit of your company" a permitted purpose and does not name purely personal use (the license page's summary says it "permits use by small businesses and other small organizations"). The Terms already grant "a personal, non-exclusive, non-transferable and revocable permission to install and use Halo on Macs that you own or control". The owner's intent is "people can use it for free but enterprises need a license", so the Terms keep that permission for personal use and hand business use to the license:

- "Permission to use the app", replacing its two paragraphs: (1) the personal permission, now "for your own personal use, not for the benefit of a business or other organization"; (2) "Halo's source code is published in the Halo repository and licensed under the PolyForm Small Business License 1.0.0 (the LICENSE file). Use of Halo for the benefit of a company is allowed under that license when the company qualifies as a small business under it; a company that does not qualify needs a commercial license from us. See Licensing (LICENSING.md) for how to ask. These terms do not grant any other license to the source code."
- "Third-party models and components": the last paragraph's first sentence ("Halo also includes software components from other projects, each under its own license; their notices are included with the app.") is untrue today, because only the OFL fonts' and llama.cpp's license files are in the bundle (D8, smoke checks 8 and 17). It becomes: "Halo also includes software components from other projects, each under its own license. Licensing (LICENSING.md) lists them and their licenses, and Settings › About names those included in the app." The Apple recognizer sentence stays. Change 24 may restore a bundled-notices sentence when it bundles them.
- Effective date: the day the change is implemented (2026-12-07 if done today; the current date is already 2026-12-07, so it may stay).
- Wording: "source-available" or no label; never the banned phrase (site-check rule 7 scans `docs/legal/`). Links use the repository prefix so site-check rule 1, the remark plugin's link subset and the app's `LegalDocument` (https links open the browser) all accept them.
- The Privacy Policy does not mention licensing (checked by grep), so it does not change.

This is a substantive legal edit; it stays a draft pending counsel review (open question O1).

### D6. Links point at `develop`

Every link to the files uses `https://github.com/camkeith/halo/blob/develop/LICENSE` and `.../blob/develop/LICENSING.md` (and `CONTRIBUTING.md`). `main` holds only the initial commit until `release/0.1.0`, so `blob/main/...` would 404 for every build before the first release, and the license is the same on both branches. Inside the repository, Markdown links are relative (`LICENSE`, `LICENSING.md`). When `release/0.1.0` lands, `add-release-pipeline` may switch the links to `main` or the owner may make `develop` the default branch; either is a one-line change per surface (recorded for change 24 in the synthesis row).

### D7. The third-party list comes from the pins, verified upstream on 2026-12-07

Scope (narrowed after review): the list covers each package pinned in the committed `Package.resolved`, each vendored source tree, each `ModelRegistry` model, the bundled fonts and the website's direct npm dependencies, plus the lock's count by license. It does not list (a) code nested inside a listed component: FluidAudio 0.18.5 ships `ThirdPartyLicenses/` (fastcluster, vbx, NemoTextProcessing, JapaneseG2P, KokoroANE-v3, LuxTts, KokoroAneSpanishFrench G2P), mlx-swift 0.31.4 builds the `mlx` and `mlx-c` submodules and lists further code in `ACKNOWLEDGMENTS.md` (starting with PocketFFT, BSD), llama.cpp carries Mozilla's llamafile sgemm (MIT) and SQLCipher contains SQLite (public domain); LICENSING.md says one sentence about these and points at those files; (b) build-only tools: XcodeGen 2.49.0, Terraform 1.17.2 and the `hashicorp/aws` provider 6.74.0, and the GitHub Actions pinned by SHA. Both belong to change 24's consolidated third-party notices. swift-crypto's BoringSSL targets are conditioned to non-Apple platforms, so no BoringSSL notice applies on macOS (review evidence, 2026-12-07).

Where each pin was read: `Halo.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved` (the only committed resolved file), `Packages/*/Package.swift`, `project.yml`, `Packages/HaloData/Vendor/{GRDB,SQLCipher}/`, `Packages/HaloML/Vendor/LlamaCPU/`, `Packages/HaloCore/Sources/HaloCore/Models/ModelRegistry.swift`, `Packages/HaloUI/Sources/HaloUI/Resources/Fonts/`, `website/package.json` and `website/package-lock.json`. Licenses were read from the GitHub license API and the LICENSE file at the pinned tag or commit, and from the Hugging Face model API and pinned LICENSE file.

| Component | Pin | Ships in | License | Evidence (2026-12-07) |
|---|---|---|---|---|
| FluidAudio | 0.18.5, `84f3724a` | HaloSpeech.xpc | Apache-2.0 | `LICENSE` at commit `84f3724a…` "Apache License Version 2.0" (the bare tag name `0.18.5` is not a raw-file ref; the commit is) |
| mlx-swift | 0.31.4, `dc43e62d` | HaloLLM.xpc | **MIT** | `LICENSE` at tag 0.31.4 "MIT License, Copyright (c) 2023 ml-explore"; About says Apache 2.0 today (fixed here) |
| Swift Numerics (apple/swift-numerics) | 1.1.1, `0c0290ff` | HaloLLM.xpc (through mlx-swift) | Apache-2.0 | `LICENSE.txt` at tag 1.1.1 |
| swift-huggingface | 1.0.1, `84ced3d4` | Halo.app | Apache-2.0 | `LICENSE` at tag 1.0.1 |
| EventSource (mattt) | 1.6.1, `c3c9534a` | Halo.app (through swift-huggingface) | MIT | `LICENSE.md` at tag 1.6.1; license API MIT |
| swift-crypto | 4.5.2, `da9d28d6` | Halo.app (through swift-huggingface) | Apache-2.0 | `LICENSE.txt` at tag 4.5.2 |
| swift-asn1 | 1.7.6, `811e7af3` | not linked (resolved only for swift-crypto's `CryptoExtras`; no `SwiftASN1` symbol in any built binary, checked 2026-12-07) | Apache-2.0 | `LICENSE.txt` at tag 1.7.6 |
| KeyboardShortcuts | 3.1.0, `772133d9` | Halo.app | MIT | `license` at tag 3.1.0 |
| GRDB (fork, vendored) | v7.12.1, `ba709ef3` | Halo.app | MIT | `Packages/HaloData/Vendor/GRDB/LICENSE`; license API MIT; add-local-store design |
| SQLCipher (vendored) | v4.20.0, `355d4db9` | Halo.app | BSD-3-Clause | `Packages/HaloData/Vendor/SQLCipher/LICENSE.txt` "BSD-3-Clause License, Copyright (c) 2025, ZETETIC LLC"; license API BSD-3-Clause |
| llama.cpp and ggml (vendored) | b12887, `e89795bf` | HaloSpeech.xpc | MIT | `Packages/HaloML/Vendor/LlamaCPU/LICENSE` "Copyright (c) 2023-2026 The ggml authors"; smoke check 17 |
| Archivo, Martian Mono | google/fonts files bundled in HaloUI and subset for the site | Halo.app, website | SIL OFL 1.1 | `OFL-Archivo.txt`, `OFL-MartianMono.txt`; DESIGN.md verification record |
| Parakeet Ultra (Core ML) | `FluidInference/parakeet-ultra-coreml@95eaa59a` | downloaded | CC-BY-4.0 | HF API `cardData.license` `cc-by-4.0`, sha matches the registry |
| Parakeet TDT 0.6B v2 (Core ML) | `FluidInference/parakeet-tdt-0.6b-v2-coreml@ee09c569` | downloaded (optional) | CC-BY-4.0 | HF API `cc-by-4.0`, sha matches |
| S1-mini Q4_K_M | `superwhisper/s1-mini-GGUF@34add00a` | downloaded | Apache-2.0 with a naming term | HF lists `other`; the pinned `LICENSE` (SHA-256 `f715982d…cb421`, matches the registry) is Apache 2.0 with the "S1-mini" by "Superwhisper" naming term |
| Website build: astro 7.4.13, @astrojs/react 7.1.9, @astrojs/markdown-remark 7.3.10, @astrojs/check 0.9.12, motion 14.14.0, react and react-dom 19.3.1, @types/react 19.3.3, @types/react-dom 19.3.0 | `website/package-lock.json` | React and Motion ship in the site's islands; the rest is build only | MIT | lock `license` fields |
| typescript 6.0.3 | lock | build only | Apache-2.0 | lock |

LICENSING.md also states the lock's transitive count by license as read from the lock (MIT 398, Apache-2.0 17, ISC 14, MPL-2.0 12, LGPL-3.0-or-later 10 (the image tool's platform binaries, build only, never shipped), BSD-2-Clause 9, BSD-3-Clause 7, and smaller counts), and that the full list is in the lock file. The implementer re-counts with the command in tasks 2.2 and writes what it prints.

Not dependencies today, so not listed as such: mlx-swift-lm, swift-transformers and swift-jinja (all planned for the LLM work, none in `Package.resolved` or any manifest). Checked anyway: mlx-swift-lm MIT, swift-transformers Apache-2.0, swift-jinja Apache-2.0 (GitHub license API); the row lands with the change that adds them (CLAUDE.md dependency rule, D9). Apple frameworks (`SpeechTranscriber`, Core ML) are part of macOS and are named once as such.

### D8. About names the license and corrects its acknowledgements

`AboutSettingsView` gains a section between the header section and Models, with header "License": a `SettingsLine` `AboutSettingsView.licenseLine` = "Halo is licensed under the PolyForm Small Business License 1.0.0. It is free for organizations with fewer than 100 people and less than 1,000,000 USD (2019) revenue in the prior tax year, and the Terms of Service also allow personal use. Larger organizations need a commercial license." and two `BrowserButton`s, `licenseTitle` "License text on GitHub" and `licensingTitle` "Free use and commercial licenses on GitHub". The line carries the thresholds so a reader can tell offline whether they qualify; "people" stands for the license's "individuals working as employees and independent contractors", and LICENSING.md quotes the exact words and the affiliate rule. Each label says what the page answers, so the two buttons are not near twins. "View source on GitHub" and "Open Halo issues" stay in the header section. `AboutSettingsActions` gains `openLicense` and `openLicensing` (default no-ops, like the others). `AboutHost` wires them to `sources.openBrowser` with the D6 URLs, next to the existing `source` and `issues` constants. Off-Mac links open the browser and say so: `BrowserButton` already draws the arrow and sets the "Opens in your browser" hint (owner directive).

`AboutSettingsViewState.software` is corrected against D7: mlx-swift "MIT license."; added rows, in this order after the existing ones: GRDB "MIT license.", SQLCipher "BSD 3-Clause license.", swift-crypto "Apache License 2.0.", EventSource "MIT license.", Swift Numerics "Apache License 2.0.". swift-asn1 has no About row because no app bundle links it (review fix, 2026-12-07). "Included with Halo." stays only on the rows that have it today (the fonts and llama.cpp, whose license files are in the built bundle, smoke checks 8 and 17); bundling the other notice files is change 24. No layout change beyond the new section; tokens and type styles as in the existing rows.

Snapshots: the existing `settings-about` entry shows the new License section at the top. A new entry `settings-about-credits` shows the corrected acknowledgements: `SettingsFixtures.paneWindow` gains `startsAtBottom: Bool = false` and passes it to `SettingsFixtures.window(_:startsAtBottom:...)`, and `aboutCreditsWindow()` is `paneWindow(6, startsAtBottom: true)`. That works because `scrollToEnd` waits 600 ms, after the tab switch, so it finds the About form's scroll view. A second new entry `legal-terms-license` shows the Terms' changed sections: `LegalWindowController.makeWindow(markdown:title:)` with a fixture excerpt of the bundled Terms, the "# Terms of Service" title line followed by the text from "## Permission to use the app" up to (not including) "## AI output can be wrong", parsed and drawn by the same `LegalDocument` and view as the real window, so both changed sections and their arrowed links are in frame (the existing `legal-terms` entry stops above them at 640 pt). Implementation note (2026-12-07): the second License button falls below the 620 pt frame of `settings-about`, so a third entry `settings-about-license` (`aboutLicenseWindow()`, About scrolled 300 pt from its top by the same helper as `startsAtBottom`, renamed `scroll(_:to:)`) shows the whole License section with both buttons. Registry 150 to 153 entries, 300 to 306 PNGs.

### D9. Website footer

`website/src/site.ts` gains `licensing = 'https://github.com/camkeith/halo/blob/develop/LICENSING.md'`. `Footer.astro` gains one `<p>` in `footer-notes`, after the font line: "Halo is licensed under the PolyForm Small Business License 1.0.0. It is free for organizations with fewer than 100 people and less than 1,000,000 USD (2019) revenue in the prior tax year, and the Terms of Service also allow personal use. Larger organizations need a commercial license. <Link href={licensing}>Licensing</Link>" (the same words as About's line). `Link` already adds `target="_blank"`, `rel="noopener"`, the arrow and the visually hidden new-tab note (site rule 14). No script or inline style, so the CSP file does not change; the page weight grows by three sentences. "Source on GitHub" stays. Visual check: `make site-preview`, then the `/browse` skill captures the index footer and `/terms/#permission-to-use-the-app` at 390 and 1440 px in light and dark into the scratchpad; the sentence wraps inside the footer grid with no horizontal scroll, the arrow and the visually hidden new-tab note follow "Licensing", and there is no gold (add-website's precedent, its tasks 10.2 and 19.3).

### D10. Docs

- README.md "License": three sentences (the license and free use, the commercial option, source-available and not open source) with links to `LICENSE`, `LICENSING.md` and `CONTRIBUTING.md`; the OFL font sentence moves into LICENSING.md's table and the README keeps "Third-party components keep their own licenses (see Licensing)." "Project documents" gains Licensing and Contributing. README line 107 (About lists model licenses) gains "and Halo's own license".
- CLAUDE.md: a status line "Exists: licensing (`openspec/changes/add-license`)…"; section 4 layout gains a line for the root files `LICENSE`, `LICENSING.md`, `CONTRIBUTING.md`; section 8 gains a **Licensing** convention (Halo's own code is PolyForm Small Business 1.0.0, never call Halo open source anywhere, LICENSE is the official text plus the Required Notice and is never edited by hand, links use `blob/develop/` until change 24) and the **Dependencies** bullet adds "and add a row to LICENSING.md and, when it ships in an app bundle, to About's acknowledgements"; the UI review count becomes 153 entries and 306 PNGs; section 9's Public repository rule names the vendored GRDB, SQLCipher and llama.cpp trees next to the fonts (review fix, 2026-12-07); section 11 drops "a LICENSE" and adds "the commercial license terms and contact, the contributor license agreement".
- `Packages/HaloUI/CLAUDE.md`: the Settings row's description of `AboutSettingsView` mentions the License section.
- `docs/research/00-synthesis.md`: section 11 row "LICENSE" becomes "PolyForm Small Business License 1.0.0 for Halo's own code, commercial license for organizations that do not qualify; decided by the owner 2026-12-07 (`add-license`)"; R20 mitigation "resolved 2026-12-07 by `add-license`"; change 24 drops "LICENSE file" from its scope and "LICENSE choice" from its blockers, and notes the `blob/develop` links to revisit; the "Also planned but small" paragraph gains "`add-license` (done 2026-12-07)".
- DESIGN.md line 637 (About: "version, the thick mark, licenses and attribution") is already true; no change. `Design/Brand/README.md` states no license for brand assets, so it does not change (O2).
- Earlier changes that called the LICENSE pending get a dated note, without rewriting their history: `add-app-scaffold/proposal.md` (out-of-scope LICENSE) and `design.md` open question 4; `add-website/proposal.md` (out-of-scope LICENSE), `design.md` lines 10, 458 and 884; `add-local-store/design.md` line 391 (About attribution for GRDB and SQLCipher now done by add-license; notice files stay with change 24). The note is appended to the end of the stale line itself (not on a new line), starting "Resolved 2026-12-07 by `add-license`: …", so the task 6.6 sweep sees it on the same line.
- `docs/research/08-build-ship.md` line 563 says "(attach them to the GitHub Release; the project is open source)". Append to the end of that line: "Resolved 2026-12-07 by `add-license`: Halo is source-available under PolyForm Small Business 1.0.0, not open source." The report is otherwise not rewritten.
- Spec ownership: the Terms requirement stays in `legal-pages` (MODIFIED "Terms of Service: use and licenses") and About's in `app-settings` (MODIFIED "Advanced and About"), following `add-dev-signing`'s MODIFIED deltas against capabilities that are not archived yet; the footer is an ADDED `website` requirement; `licensing` owns only LICENSE, LICENSING.md, CONTRIBUTING.md and the third-party list. So each surface has one owning capability after archive. Archive order: `add-website` and `add-app-settings` are archived before this change, because the MODIFIED deltas need `openspec/specs/legal-pages/` and `openspec/specs/app-settings/` to exist (`openspec validate --strict` reports this as information, not an error, as it does for `add-dev-signing`).

### D10a. No new guard

A docs-check rule pinning the LICENSE prefix hash was considered and rejected: the file is written once and changes only by owner decision, and the review of this change verifies it. Site-check rule 7 already keeps "open source" off the site and the legal docs.

## Integration with in-flight changes

Sibling worktrees may also edit README.md, CLAUDE.md (status lines, snapshot count), `docs/research/00-synthesis.md`, `App/WindowSnapshot.swift` and the Terms. This change keeps each edit to a named section or one line, so the lead resolves conflicts by keeping both sides; the snapshot count in CLAUDE.md is recomputed at merge (153 here assumes develop's 150). If another change edits `docs/legal/terms.md`, the lead keeps both edits, re-copies it to `App/Resources/Legal/terms.md`, and sets the later effective date.

## Risks

- **Personal use relies on the Terms (D5), not the license.** If counsel reads it differently, LICENSING.md and the Terms change together; the LICENSE does not. Mitigation: O1.
- **Licensor named by a GitHub handle.** A copyright notice normally names a legal person; "camkeith" is what the owner allowed. Counsel may want a legal name later (O3).
- **Links to `develop`.** A future branch rename breaks them; they are four constants (About two, site one, Terms text) plus README relative links. Change 24 revisits.
- **Commercial requests through public issues.** An issue that says only "please contact me" leaks nothing, but the owner must then offer a private channel by hand. O3's contact address removes the step.
- **Third-party drift.** A new dependency could ship without a LICENSING.md row. Mitigation: the CLAUDE.md dependency rule (D10) and reviewers; full notices are change 24.
- **Site checks.** The new footer link and Terms links must stay under the repository prefix (rule 1) and open in a new tab (rule 14); `make site-check` covers both.

## Open questions

- O1 (owner and counsel): keep personal use in the Terms (default adopted), or also offer PolyForm Noncommercial 1.0.0 as an alternative license, which names personal and noncommercial-organization uses in the license itself?
- O2 (owner): should LICENSING.md say the license grants no rights to the Halo name, mark and brand assets? The repository does not address brand licensing today, so this change says nothing (default).
- O3 (owner and counsel): name a legal entity or person as licensor instead of the GitHub account, and set a contact address for commercial licenses.
- O4 (owner): the contributor license agreement text and where contributors sign it.

## Review decisions

Plan review on 2026-12-07 (scope, platform, verification and product lenses). Applied:

- Spec ownership: Terms and About requirements moved into MODIFIED deltas of `legal-pages` and `app-settings`, the footer into an ADDED `website` requirement; `licensing` keeps LICENSE, LICENSING.md, CONTRIBUTING.md and the third-party list (D10, proposal Impact).
- Third-party scope narrowed to what the plan checks (pinned packages, vendored trees, models, fonts, direct npm dependencies, lock counts); nested code and build-only tools are named and left to change 24 (D7, option (a) of the finding; adding build-tool rows now was not chosen, because they ship in nothing and change 24 owns consolidated notices).
- Terms: the false "notices are included with the app" clause is replaced (D5); `docs/research/08-build-ship.md` gets a dated note (D10); task 6.6 gains an "open source" sweep.
- Task verifies fixed: LICENSE threshold and definition checked whitespace-normalized (2.1); per-row license checks (2.1); About URL and wiring greps (4.3); Terms and CONTRIBUTING checks (2.3, 3.1); `paneWindow` gains `startsAtBottom` (4.4, D8); notes appended to the stale line and LICENSING.md excluded from the sweep, with D3 item 6 reworded so the sentence would not match anyway (6.5, 6.6).
- Product: thresholds in About's line and the footer (D8, D9); distinct button labels (D8); commercial requests carry no company details (D3, D4); a `legal-terms-license` snapshot (D8); browse captures of the footer and Terms page at 390 and 1440 px in light and dark (D9, task 5.3); a Common cases list (D3).

Partly taken or adjusted, with reasons:

- "Consider moving View source on GitHub into the License section": not taken. Source and issues are project links that sit with the version in the header today, the `app-settings` scenario "Browser control" names that control, and moving it changes a reviewed layout for no gain in answering the licensing question; the two new labels already say what each license link answers.
- `legal-terms-license` uses a fixture excerpt of the Terms (title plus the two changed sections) instead of scrolling the real window to a heading: `LegalDocumentView` has no scroll target, and adding one would be new app code for a snapshot only. The excerpt is parsed and drawn by the same `LegalDocument` and view, so the rendering and links are the ones users see.
- The commercial request flow says the owner "replies there with a private way to continue"; that channel is the owner's to choose (O3), so the plan commits to the reply, not to a specific channel.

Rejected: none.
