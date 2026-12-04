# Proposal: add-website

## Why

Halo has no public face. The repository is the only place to learn what Halo is, and its README is written for developers. The owner asked (2026-12-04, verbatim): "we should also have a really clean professional website that has high quality ux animations to market this for a coming soon to the app store otherwise just link to the github repo", then "the page should just show its features", then "everything should be fully built out tos , pp , and settings on the app itself".

This change adds that website: one static page that shows Halo's features, each with a crafted animated demonstration, plus a Privacy Policy and Terms of Service page, all hosted on GitHub Pages from `website/`. The in-app Settings scene and the in-app display of the two legal documents are a separate app change (`add-app-settings`); this change makes the legal Markdown the single source that change bundles.

Two facts shape the copy. Halo is not going to the Mac App Store (synthesis D23: Developer ID, notarized DMG, not sandboxed, because system-wide hotkeys and text insertion cannot work inside the App Store sandbox), so the page says "Coming soon for Mac" and its only action is a link to the GitHub repository. And Halo is unreleased: most features on the page are planned changes, so every claim comes from the synthesis or research report 14, every figure sits inside an illustrative demo hallmark, and the footer says so.

The bar is the owner-requested study of wisprflow.ai (session scratchpad `site-inspiration/`): learn its pacing, staging and mobile behavior, copy nothing, name no competitor, and beat it on privacy (zero third-party requests against about 159 requests to about 45 hosts), dark mode, reduced motion, honesty and length (about 9 viewports against about 20).

This change has no dependency edge in synthesis section 10; it slots in as row 2b (like `fix-main-window-chrome`). It touches no Swift code.

## What Changes

- **`website/`** at the repository root: static HTML, CSS and a small vanilla JavaScript file, zero dependencies, no build step at deploy time, no framework, no CDN, no cookies, no analytics, no third-party request of any kind. Relative URLs only, so the site works under `https://camkeith.github.io/halo/`.
  - `index.html`: nav, hero, six feature sections (Dictation as one short sticky scene of Hold, Let go and Lands; Meetings; Second brain with notes and the timeline graph; Ask with cited answers and Undo; the floating bar and the notch island; On this Mac), and a footer. No testimonials, pricing, blog, team, newsletter, email capture, cookie banner or FAQ.
  - Each feature has an HTML and SVG demonstration built from Touchstone's real component specs at true size, which plays once when scrolled into view (resetting only if it leaves before it finished, with a Skip control while it plays), ends on a hallmark that says where the words were made, and then rests with no work running. Several demos stay operable afterwards (the graph timeline, the meeting and Ask citation anchors, Ask's Undo and Redo).
  - `privacy.html` and `terms.html`, generated from `docs/legal/privacy.md` and `docs/legal/terms.md`, in a calm long-form layout with a table of contents and an effective date; linked as "Privacy" and "Terms" from the footer of every page.
  - `404.html` in the same style; favicon, apple-touch-icon and an Open Graph image made from Halo's own brand assets; `theme-color` for both schemes.
  - Self-hosted Archivo and Martian Mono, instanced and subset to WOFF2 with the fontTools already installed under `/opt/anaconda3`, shipped with their OFL license files. SF Pro and New York come from the system font stacks; no Apple font, logo, glyph, badge or product image is used.
- **Generated tokens for the web.** `Scripts/gen-design.py` (run by `make design`) also writes `website/assets/tokens.css`: every color for Limestone (light) and Lydite (dark) through `prefers-color-scheme`, a `.lydite` scope for surfaces that stay dark in both schemes (the hero plate and the notch island), High Contrast values under `prefers-contrast: more`, motion durations and curves, spacing, radii, type sizes and the bar and popover shadows. `make lint` fails when it is out of date. `tokens.json` itself is not changed.
- **Generated site pages.** A new `Scripts/gen-site.py` (stdlib only, run by `make design`) renders the two legal Markdown files into HTML with a shared template, writes the shared nav and footer into every page between markers, and stamps the availability line from one constant in `Scripts/site/site.json`. `make lint` fails when any generated part is out of date.
- **`make site`** serves the site on 127.0.0.1 only, at `http://127.0.0.1:8787/halo/` so local paths match production. **`make site-check`** runs the generators' checks and a new `Scripts/site-check.py`, which fails on any absolute `http(s)` URL other than the repository and the canonical and Open Graph URLs, a missing `alt`, a broken internal link or asset reference, an em dash, a literal color outside `tokens.css`, a network or cookie API in the script, a banned phrase ("open source", competitor names on the features page), a stray availability string, a hallmark whose figure disagrees with its animated duration, missing page metadata, or a page over its weight budget. `make lint` runs the same checks, so CI enforces them.
- **GitHub Pages workflow** `.github/workflows/pages.yml`: on push to `develop` touching `website/**` or the workflow, and on `workflow_dispatch`; actions pinned by full commit SHA; a build job (`contents: read`) runs `make site-check` and uploads `website/` as the Pages artifact; a deploy job alone holds `pages: write` and `id-token: write`.
- **Docs:** README.md (a short Website section), CLAUDE.md (layout rows for `website/` and `docs/legal/`, the two make targets, a rule paragraph for the site), DESIGN.md (web font loading becomes self-hosted; Decisions Log row), and a synthesis section 10 row 2b for `add-website`.

## Out of scope

- **In-app Settings and in-app legal documents** (`add-app-settings`): that change bundles `docs/legal/*.md` and shows them offline. This change only keeps the Markdown plain enough to bundle.
- **A LICENSE file and any open source claim** (`add-release-pipeline`, owner decision): the page says "Source on GitHub" and the Terms say the source code is governed by the license in the repository once one is published.
- **Downloads, release notes, an update appcast** (`add-release-pipeline`): the page has no download link until a notarized DMG exists.
- **A custom domain, a contact email, a legal entity name, governing law and counsel review**: owner decisions listed in design.md; the documents use neutral wording that is true today.
- **Exporting the ribbon centerline from `Design/Brand/source/geom.py`** for a stroke-mask meter: `skia-pathops` is not installed; the demos reveal each lobe with a clip-path wipe instead (design.md D10, K4).
- **The `island-hull` color token**: `add-notch-island` task 1.3 adds it to `tokens.json`; until then the island illustration uses the app icon's deepest ground (design.md D6).
- **Any Swift, Xcode project or app behavior change.** `make build`, `make test` and `make snapshots` are not run by this change; CI builds the pull request.

## Capabilities

### New Capabilities

- `website`: the features page, its demonstrations, motion, reduced motion, responsive layout, light and dark, accessibility, honesty rules, metadata, icons and the 404 page.
- `legal-pages`: the Privacy Policy and Terms of Service as canonical Markdown, their generated pages, their required content and their placement on the site.

### Modified Capabilities

- `build-system`: the generated `tokens.css`, the site generator and its check, `make site` and `make site-check`, the site checks inside `make lint`, and the GitHub Pages workflow (ADDED requirements; `openspec/specs/` is still empty).

## Impact

- **New:** `website/` (`index.html`, `privacy.html`, `terms.html`, `404.html`, `assets/tokens.css` (generated), `assets/site.css`, `assets/site.js`, `assets/fonts/` (two WOFF2 files and two OFL files), `assets/brand/` (byte copies of Design/Brand SVGs plus the icon and Open Graph images)); `docs/legal/privacy.md`, `docs/legal/terms.md`; `Scripts/gen-site.py`, `Scripts/site/` (`site.json`, `nav.html`, `footer.html`, `legal.html`); `Scripts/site-check.py`; `.github/workflows/pages.yml`.
- **Changed:** `Scripts/gen-design.py`, `Makefile`, README.md, CLAUDE.md, DESIGN.md, `docs/research/00-synthesis.md`.
- **Not changed:** `Design/System/tokens.json`, `Packages/HaloUI/Sources/HaloUI/Generated/Tokens.swift`, any Swift file, `project.yml`, `ci.yml`.
- **No new dependency.** The deployed site has none. Font conversion uses the fontTools 4.51.0 and brotli already installed under `/opt/anaconda3`, run once by a developer with the recorded command; the derived files are committed.
- **Network:** visitors' browsers request only files from the site's own origin. GitHub Pages hosts it and may log visitors' IP addresses under GitHub's privacy statement, which the Privacy Policy says.
- **Owner actions:** enable GitHub Pages with the source "GitHub Actions", restrict the `github-pages` environment's deployment branches to `develop` only, and the legal decisions in design.md "Owner decisions".
