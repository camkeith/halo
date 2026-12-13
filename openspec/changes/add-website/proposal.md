# Proposal: add-website

## Why

Halo has no public face. The repository is the only place to learn what Halo is, and its README is written for developers. The owner asked (2026-12-04, verbatim): "we should also have a really clean professional website that has high quality ux animations to market this for a coming soon to the app store otherwise just link to the github repo", then "the page should just show its features", then "everything should be fully built out tos , pp , and settings on the app itself".

This change adds that website: one static page that shows Halo's features, each with a crafted animated demonstration, plus a Privacy Policy and Terms of Service page, built with Astro from `website/` and hosted on AWS (a private S3 bucket behind CloudFront, by Terraform in `infra/website/`). The in-app Settings scene and the in-app display of the two legal documents are a separate app change (`add-app-settings`); this change makes the legal Markdown the single source that change bundles.

Two facts shape the copy. Halo is not going to the Mac App Store (synthesis D23: Developer ID, notarized DMG, not sandboxed, because system-wide hotkeys and text insertion cannot work inside the App Store sandbox), so the page says "Coming soon for Mac" and its only action is a link to the GitHub repository. And Halo is unreleased: most features on the page are planned changes, so every claim comes from the synthesis or research report 14, every figure sits inside an illustrative demo hallmark, and the footer says so.

The bar is the owner-requested study of wisprflow.ai (session scratchpad `site-inspiration/`): learn its pacing, staging and mobile behavior, copy nothing, name no competitor, and beat it on privacy (zero third-party requests against about 159 requests to about 45 hosts), dark mode, reduced motion, honesty and length (about 9 viewports against about 20).

**Replan (2026-12-04).** After the first five task sections were committed (web tokens, fonts and brand assets, a Python site generator, the legal documents), the owner moved the site to Astro with React islands, strict TypeScript and Motion, and its hosting from GitHub Pages to AWS; the session's user added: "also feel free to use aws to deploy the static page once it is ready". The lead reads "the app" in that request as the website, not the Mac app (design.md D28). This proposal describes the replanned change; design.md keeps the superseded decisions, marked as such.

This change has no dependency edge in synthesis section 10; it slots in as row 2b (like `fix-main-window-chrome`). It touches no Swift code.

## What Changes

- **`website/`** at the repository root becomes an **Astro project** (static output) with **React islands** and strict TypeScript. Every page (`/`, `/privacy/`, `/terms/`, `/404.html`) is prerendered HTML that reads fully without JavaScript. Exact npm pins at least 7 days old, a committed `package-lock.json`, `.npmrc` with `engine-strict`, `ignore-scripts` and `save-exact`, Node pinned in `.nvmrc` and `engines`, licenses recorded (design.md D29, D30). Astro telemetry is disabled in every target. At runtime the site makes no third-party request, sets no cookies and runs no analytics.
  - The features page: nav, hero, six feature sections (Dictation as one short sticky scene of Hold, Let go and Lands; Meetings; Second brain with notes and the timeline graph; Ask with cited answers and Undo; the floating bar and the notch island; On this Mac), and a footer, with the copy of design.md D4. No testimonials, pricing, blog, team, newsletter, email capture, cookie banner or FAQ.
  - Each demonstration is a React island (`client:visible`) animated with **Motion**'s React API on the Web Animations API, built from Touchstone's component specs at true size. The server renders its end frame; it plays once when scrolled into view, ends on a hallmark that says where the words were made, and then rests with nothing running. A JavaScript budget (110 KB gzip-compressed on the features page, none on the other pages) is enforced (D31).
  - **Legal pages** render `docs/legal/privacy.md` and `docs/legal/terms.md` directly through Astro's Markdown pipeline (one source; a remark plugin keeps the plain subset, rewrites the cross-links and lifts the title and effective date), in a calm long-form layout with a table of contents; linked as "Privacy" and "Terms" from every footer (D32). The Privacy Policy describes the AWS hosting with no access logs.
  - Self-hosted Archivo and Martian Mono (the WOFF2 subsets already made, with their OFL files), system stacks for SF Pro and New York; brand SVGs, favicon, apple-touch-icon and Open Graph image from Halo's own brand assets; a 404 page in the same style (D33, D34).
- **Generated tokens for the web.** `Scripts/gen-design.py` (run by `make design`) writes `website/src/styles/tokens.css`: every color for Limestone and Lydite through `prefers-color-scheme`, a `.lydite` scope, High Contrast values, motion durations and curves, spacing, radii, type sizes and shadows. `make lint` fails when it is out of date. `tokens.json` itself is not changed.
- **One site URL.** `SITE_URL` is set once in the Makefile (local default), read by `astro.config.mjs`, and overridden by the deploy with the CloudFront domain from `terraform output` (D34).
- **Content Security Policy** from one file, `infra/website/content-security-policy.txt`: only `'self'` plus the hashes of the inline code Astro emits for islands; sent by CloudFront and by `astro preview` (D35).
- **`Scripts/site-check.py`** checks the built site and the sources: absolute URLs, same-origin loads, alt text, links and assets, em dashes, literal colors, banned phrases, the availability string, hallmark figures, metadata, CSP hashes, page and JavaScript budgets, and no logging resources in Terraform (D36).
- **AWS hosting** in `infra/website/` (Terraform and the AWS provider pinned exactly, `us-east-1`, local state): a private S3 bucket (public access blocked, bucket owner enforced, SSE-S3, versioning), CloudFront with Origin Access Control, redirect to HTTPS, HTTP/2 and HTTP/3, `PriceClass_100`, compression, a directory-index CloudFront Function, a 404 error response, a response headers policy (HSTS, nosniff, Referrer-Policy, Permissions-Policy, CSP, frame denial), and no access logging of any kind (D37).
- **Make targets:** `make site` (dev server on 127.0.0.1:8787), `make site-build`, `make site-preview`, `make site-check`, `make site-deploy` (the lead only: refuses a dirty tree or missing Terraform outputs; syncs `dist/` to the bucket with immutable caching for hashed files and no-cache for the rest; invalidates CloudFront) and `make infra-check` (Terraform fmt, init without a backend, validate) (D38, D40).
- **Website CI** `.github/workflows/website.yml` on pull requests touching the site, the infrastructure, the legal Markdown or the tokens: actions pinned by full commit SHA, `contents: read`, Node from `.nvmrc`, `make site-check`, a pinned Terraform and `make infra-check`. No deploy from CI (D39).
- **Removed** (built in the first plan, replaced): `Scripts/gen-site.py`, `Scripts/site/`, the generated `website/privacy.html` and `website/terms.html`, the old `make site`, and the generator's checks in `make design` and `make lint`. No GitHub Pages workflow is written.
- **Docs:** README.md (a Website section), CLAUDE.md (layout rows for `website/` and `infra/website/`, the make targets, a website rules paragraph with the AWS deploy rule and the no-logs promise), DESIGN.md (web font loading), and the synthesis section 10 row 2b (D41).

## Out of scope

- **In-app Settings and in-app legal documents** (`add-app-settings`): that change bundles `docs/legal/*.md` and shows them offline. This change only keeps the Markdown plain enough to bundle.
- **A LICENSE file and any open source claim** (`add-release-pipeline`, owner decision): the page says "Source on GitHub" and the Terms say the source code is governed by the license in the repository once one is published. Resolved 2026-12-07 by `add-license`: Halo's own code is under the PolyForm Small Business License 1.0.0 (LICENSE at the root, plain words in LICENSING.md); the footer states it and the Terms name it. Halo is source-available, never called open source.
- **Downloads, release notes, an update appcast** (`add-release-pipeline`): the page has no download link until a notarized DMG exists.
- **A custom domain, an ACM certificate, Route 53, a remote Terraform state backend, a contact email, a legal entity name, governing law and counsel review**: owner decisions listed in design.md; the site is served at its CloudFront address and the documents use neutral wording that is true today.
- **Running `terraform apply` or deploying**: agents never touch AWS beyond `terraform fmt`, `init -backend=false`, `providers lock` and `validate`; the lead applies and deploys after merge.
- **Exporting the ribbon centerline from `Design/Brand/source/geom.py`** for a stroke-mask meter: `skia-pathops` is not installed; the demos reveal each lobe with a clip-path wipe instead (design.md D10, K4).
- **The `island-hull` color token**: `add-notch-island` task 1.3 adds it to `tokens.json`; until then the island illustration uses the app icon's deepest ground (design.md D6).
- **Any Swift, Xcode project or app behavior change.** `make build`, `make test` and `make snapshots` are not run by this change; CI builds the pull request.

## Capabilities

### New Capabilities

- `website`: the features page, its demonstrations, motion, reduced motion, responsive layout, light and dark, accessibility, honesty rules, metadata, icons and the 404 page.
- `legal-pages`: the Privacy Policy and Terms of Service as canonical Markdown, their generated pages, their required content and their placement on the site.

### Modified Capabilities

- `build-system`: the generated `tokens.css`, the Astro project and its dependency policy, `make site`, `site-build`, `site-preview`, `site-check`, `site-deploy` and `infra-check`, the site check, the CSP file, the AWS infrastructure and the website CI workflow (ADDED requirements; `openspec/specs/` is still empty).

## Impact

- **New:** `website/` (`package.json`, `package-lock.json`, `.npmrc`, `.nvmrc`, `astro.config.mjs`, `tsconfig.json`, `public/` (brand SVGs, icons, Open Graph image, OFL files), `src/` (pages, layouts, components, seven islands, `site.ts`, the legal collection and remark plugin, `styles/tokens.css` (generated) and `site.css`, `assets/fonts/`, `data/graph.ts`)); `docs/legal/privacy.md`, `docs/legal/terms.md`; `infra/website/` (Terraform, lock file, CSP file, CloudFront Function, `.gitignore`); `Scripts/site-check.py`, `Scripts/site-deploy.sh`, `Scripts/install-terraform.sh`; `.github/workflows/website.yml`.
- **Changed:** `Scripts/gen-design.py`, `Makefile`, `.gitignore`, README.md, CLAUDE.md, DESIGN.md, `docs/research/00-synthesis.md`; the brand generator and its outputs for the thick hourglass (D43): `Design/Brand/source/` (`make.py`, `brand.py`, `lint_colors.py`), `Design/Brand/logo/` (new `halo-mark-thick*.svg`, regenerated lockups and banner), `Design/Brand/Glyphs/` (and, for the bar motion of D42, the new `halo-live.json` geometry), `Design/Brand/preview-sheet.png`, `Design/Brand/README.md`.
- **Removed:** `Scripts/gen-site.py`, `Scripts/site/`, `website/assets/`, `website/privacy.html`, `website/terms.html` (all added earlier on this branch).
- **Not changed:** `Design/System/tokens.json`, `Packages/HaloUI/Sources/HaloUI/Generated/Tokens.swift`, any Swift file, `project.yml`, `ci.yml`.
- **Dependencies (build only):** `astro`, `@astrojs/react`, `@astrojs/check`, `typescript`, `react`, `react-dom`, `motion`, `@types/react`, `@types/react-dom`, pinned exactly with licenses in design.md D30; Terraform and the `hashicorp/aws` provider pinned exactly. React, React DOM, Motion and Astro's island runtime ship to visitors' browsers as same-origin files.
- **Network:** visitors' browsers request only files from the site's own origin. AWS (CloudFront and S3) serves it with no access logs; AWS processes visitors' IP addresses to deliver it, which the Privacy Policy says. Builds contact the npm registry; CI also downloads the pinned actions and Terraform.
- **Owner and lead actions:** the AWS account; `terraform apply` and the first `make site-deploy` by the lead after merge; a remote state backend and a custom domain later; the legal decisions in design.md "Owner decisions".
