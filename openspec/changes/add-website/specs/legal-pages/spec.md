# Spec Delta: legal-pages

## Purpose

Adds the Privacy Policy and Terms of Service: canonical plain Markdown in `docs/legal/`, rendered on the site through Astro's Markdown pipeline, the content each must cover, and how they are linked and laid out. (Replanned 2026-12-04, design.md D28 and D32: the Python renderer is superseded.)

## ADDED Requirements

### Requirement: Canonical plain Markdown
`docs/legal/privacy.md` and `docs/legal/terms.md` SHALL be the only sources of the two documents. Each SHALL start with one `# ` title and a line `Effective date: YYYY-MM-DD`, and SHALL use only `## ` and `### ` headings, paragraphs, flat lists, bold, inline code and links to the other legal document (`privacy.md` or `terms.md`) or to repository URLs, so the app can bundle the same files. The website build SHALL fail with the file and line on any other construct.

#### Scenario: Unsupported construct
- **WHEN** a line starting with `|` or `<` is added to `docs/legal/terms.md` and `make site-build` runs
- **THEN** `astro build` prints the file, the line number and the unsupported construct and exits 1

### Requirement: Cross-document links and outside documents
The website build SHALL rewrite links to the other legal document to its page on the site (`/privacy/` or `/terms/`, keeping any fragment), leaving the Markdown unchanged. Outside documents (the GitHub Privacy Statement, the GitHub Terms of Service, the Hugging Face Privacy Policy, the AWS Privacy Notice) SHALL be named exactly in text, not linked.

#### Scenario: Cross-document link
- **WHEN** `docs/legal/privacy.md` links to `terms.md#recording-and-consent` and `make site-build` runs
- **THEN** the built privacy page links to `/terms/#recording-and-consent`, that fragment exists on the terms page, and the Markdown still reads `terms.md#recording-and-consent`

### Requirement: Legal pages through Astro Markdown
The website SHALL render `docs/legal/privacy.md` and `docs/legal/terms.md` directly through Astro's Markdown pipeline into `/privacy/` and `/terms/`, with no generated copy committed. Quote and dash substitution SHALL be off, so the page text matches the Markdown.

#### Scenario: Edit shows up on the next build
- **WHEN** a sentence in `docs/legal/privacy.md` changes and `make site-build` runs
- **THEN** the built privacy page shows the new sentence, and no other file needs regenerating

#### Scenario: Old generator removed
- **WHEN** the repository is searched for `gen-site.py`, `Scripts/site/`, `website/privacy.html` and `website/terms.html`
- **THEN** none exists

### Requirement: Legal page layout
Each legal page SHALL have the shared nav and footer, the Markdown title as the only `h1`, the effective date in Martian Mono, a table of contents linking every `## ` heading, and body text at most 680 px wide, in light and dark, with no JavaScript and no animation beyond the shared chrome.

#### Scenario: Table of contents
- **WHEN** the privacy page is opened and a table of contents entry is activated
- **THEN** the page scrolls to the matching section heading

#### Scenario: No script
- **WHEN** the built privacy and terms pages are read
- **THEN** neither contains a `script` element

### Requirement: Privacy Policy: data on the Mac
The Privacy Policy SHALL state, consistent with synthesis sections 8 and 11, that Halo has no account, telemetry, analytics, advertising or sale of data; that audio, transcripts, dictation history, meetings, notes and their history, the knowledge graph and agent conversations are processed and stored on the Mac in an encrypted library with a recovery key; and that Apple's on-device recognizer is used only for languages already installed on the Mac.

#### Scenario: Local processing statement
- **WHEN** the Privacy Policy is read
- **THEN** it says where Halo stores data, that the library is encrypted, and what the recovery key is for

### Requirement: Privacy Policy: context read and clipboard
The Privacy Policy SHALL state plainly what the per-dictation context read collects (the focused field's role, selected text, text before the cursor, window title and browser address), when it happens (at key-down, only when enabled and allowed for that app), and what is kept (accepted dictionary names and the replacement log); that password fields are refused; and how the clipboard is used during insertion (marked concealed and transient, then restored).

#### Scenario: Context read
- **WHEN** the section on permissions is compared with synthesis 2.8 (Context), 4.3 and 8.5
- **THEN** every field of the context read, the stored exceptions and the clipboard handling are listed, and nothing says the read is never stored without naming those exceptions

### Requirement: Privacy Policy: what leaves the Mac
The Privacy Policy SHALL have a section on what leaves the Mac in three parts: what happens automatically unless turned off, what happens only when the user acts, and files the user writes out. It SHALL NOT describe update checks as happening only when the user acts, and SHALL say the Offline switch blocks the network items and does not affect exported files.

#### Scenario: Network list
- **WHEN** the section on what leaves the Mac is compared with synthesis section 8 items 2, 3, 8 and 11 and decision D11
- **THEN** every path there is listed in the right part, update checks are not described as happening only when the user acts, and no other path is claimed

### Requirement: Privacy Policy: network paths
The automatic part SHALL cover update checks to an appcast on GitHub once updates ship (on by default, off in Settings, blocked by Offline, with GitHub seeing the IP address). The part on user actions SHALL cover model search and downloads from huggingface.co (IP address visible, sizes shown first), MCP servers and remote tools including packages Halo installs for them, an external engine, the external read surfaces when enabled, and links and remote images the user opens.

#### Scenario: Update checks
- **WHEN** the automatic part is read
- **THEN** it says update checks are on by default, can be turned off in Settings and are blocked by the Offline switch

### Requirement: Privacy Policy: files written out
The part on files the user writes out SHALL say that Export, Export everything and Mirror to folder write plaintext copies outside the encrypted library to a folder the user picks, that a synced folder carries those copies off the Mac, and that the optional scheduled export is sealed to the recovery key.

#### Scenario: Synced folder
- **WHEN** the part on files written out is read
- **THEN** it names Export, Export everything and Mirror, and says a synced folder such as iCloud Drive carries their plaintext copies off the Mac

### Requirement: Privacy Policy: permissions and retention
The Privacy Policy SHALL explain each macOS permission Halo asks for and why, and that it never asks for Screen Recording; meeting consent; retention and deletion (30-day defaults, Trash, Delete now, snapshot and Time Machine caveats, no secure-erase promise, and that removing the app leaves the library); that diagnostics leave only when exported; children; changes; and contact.

#### Scenario: Honesty review
- **WHEN** a reviewer checks each statement of `docs/legal/privacy.md` against the synthesis and report 14
- **THEN** every statement has a source and none promises more than the design (for example, no "secure erase" and no "nothing ever leaves")

### Requirement: Privacy Policy: the website
The Privacy Policy SHALL say that the website is served by Amazon Web Services (Amazon CloudFront and Amazon S3) with no access logs, no cookies and no analytics scripts or tracking; that AWS shows the project aggregate traffic reports and how long they cover; and that AWS processes visitors' request data on the project's behalf, under the AWS Privacy Notice for its own purposes, possibly in the United States and other countries.

#### Scenario: Website hosting
- **WHEN** the website section of the Privacy Policy is read
- **THEN** it names Amazon CloudFront and Amazon S3, says no access logs are turned on, no cookies are set and no analytics scripts or tracking run, describes the aggregate reports (at most 60 days for the reports by page, linking site, country, browser and operating system; request counts, data transferred and error rates as hourly metrics for up to 15 months and as totals on AWS bills), says AWS processes visitors' IP addresses and other request data on our behalf, possibly in the United States and other countries, names the AWS Privacy Notice, says links to the source code and the issues page lead to GitHub under the GitHub Privacy Statement, and does not mention GitHub Pages

### Requirement: Privacy Policy: recording indicator
The Privacy Policy SHALL say that Halo never records on its own and shows that it is recording for as long as it records, in the bar or, while the bar is hidden (for example while presenting), with a dot in the menu bar.

#### Scenario: Hidden bar
- **WHEN** the meetings section of the Privacy Policy is compared with the features page's Meetings copy
- **THEN** both say the indicator is in the bar or the menu bar, and neither says the bar shows Recording the whole time

### Requirement: Terms of Service: use and licenses
The Terms of Service SHALL cover what Halo is; eligibility; a personal, revocable permission to use the app; that the source code is published on GitHub and governed by the repository's license once one is published, without granting or claiming an open source license; and third-party models and components under their own licenses with attribution matching `ModelRegistry` (Parakeet models under CC BY 4.0, "S1-mini" by "Superwhisper" under Apache-2.0 with its naming term).

#### Scenario: Attribution matches the registry
- **WHEN** the model attributions in `docs/legal/terms.md` are compared with the `license` and `attribution` fields in `Packages/HaloCore/Sources/HaloCore/Models/ModelRegistry.swift`
- **THEN** every registry model is named with the same license and credit

### Requirement: Terms of Service: responsibilities and limits
The Terms of Service SHALL say that AI output can be wrong; that the user is responsible for consent before recording and for recording laws; that the user is responsible for agent actions they allow, including effects outside the Mac; and SHALL cover acceptable use, no warranty, limitation of liability, termination, changes and contact.

#### Scenario: Recording consent
- **WHEN** the Terms are read
- **THEN** a section says the user must tell people and get their consent before recording, and some places require everyone's consent

### Requirement: Publisher, contact and no placeholders
Both documents SHALL name the publisher as "the Halo project", SHALL give the repository's issues page as the contact with a note that issues are public, SHALL contain no personal name, email address or postal address, and SHALL contain no bracketed placeholder, TODO or draft marker. Both SHALL open by saying Halo is not yet available and that they describe the app as designed and the website as it works today. Both SHALL name the model "S1-mini" with that exact casing wherever it is named.

#### Scenario: No placeholders
- **WHEN** both Markdown files are searched for `[`-delimited placeholders without a link target, "TODO", "TBD", "lorem" and `@`
- **THEN** there is no match

### Requirement: Linked from every page
Every page of the site SHALL link to `/privacy/` as "Privacy" and to `/terms/` as "Terms" in its footer.

#### Scenario: Footer links
- **WHEN** the footer of the built features page, 404 page, privacy page or terms page is read
- **THEN** it contains the links "Privacy" and "Terms" and both resolve
