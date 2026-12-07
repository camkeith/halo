# Spec Delta: licensing

## Purpose

Defines how Halo's own code is licensed, how that is stated in the repository (`LICENSE`, `LICENSING.md`, `CONTRIBUTING.md`), and how third-party licenses are listed. The Terms of Service, Settings › About and the website footer state the license under their own capabilities (`legal-pages`, `app-settings`, `website`).

## ADDED Requirements

### Requirement: License file
The repository root SHALL contain `LICENSE` whose first 4,389 bytes are the official plain text of PolyForm Small Business License 1.0.0 as served at `https://polyformproject.org/licenses/small-business/1.0.0.txt`, unmodified (SHA-256 `2f81e317d36f83a199c9fa10bcb250775fd90510303eaeb15aac2d8f0c1fc2d6`), followed by one empty line and the line `Required Notice: Copyright 2026 CSK Venture Holdings, Inc. (https://github.com/camkeith/halo)`. The file SHALL NOT contain a personal name, email or postal address.

#### Scenario: License text is the official text
- **WHEN** a reviewer hashes the first 4,389 bytes of `LICENSE`
- **THEN** the SHA-256 equals the pinned hash and the first line is "# PolyForm Small Business License 1.0.0"

#### Scenario: Required notice present
- **WHEN** a reviewer reads the last line of `LICENSE`
- **THEN** it is exactly `Required Notice: Copyright 2026 CSK Venture Holdings, Inc. (https://github.com/camkeith/halo)`

### Requirement: Licensing page
The repository root SHALL contain `LICENSING.md` that states in plain words that Halo's own code is licensed under PolyForm Small Business License 1.0.0, that Halo is source-available and not open source, who may use Halo free, who needs a commercial license and how to ask for one, the contribution rule, and that it is a summary and not legal advice.

#### Scenario: Commercial license request
- **WHEN** a company that does not qualify wants to use Halo
- **THEN** LICENSING.md tells it to open an issue titled "Commercial license request" on the Halo issues page that says only "please contact me", with no company name, size, revenue or other details, says the owner replies there with a private way to continue, and says this holds until the owner publishes a contact address

### Requirement: Licensing page quotes the license
LICENSING.md SHALL quote the license's small business thresholds and its "Your company" definition exactly as the license states them, and SHALL answer the common cases in plain words.

#### Scenario: Small business thresholds quoted
- **WHEN** a reader looks for who may use Halo free at work
- **THEN** LICENSING.md quotes "fewer than 100 total individuals working as employees and independent contractors, and less than 1,000,000 USD (2019) total revenue in the prior tax year" and says the revenue figure is adjusted for inflation as the license describes

#### Scenario: Common cases
- **WHEN** a reader wants to know whether their own situation is free
- **THEN** LICENSING.md answers, marked as part of the draft for counsel review: personal notes and messages are free under the Terms; a freelancer or sole proprietor is free for work for their own business while under the thresholds, but a task for a client at or over either threshold needs a commercial license; work for an organization at or over either threshold, including a nonprofit, school or government body, needs a commercial license, even on a personal Mac

### Requirement: Third-party licenses listed from the pins
LICENSING.md SHALL list, with its pinned version and its license, each Swift package pinned in the committed `Package.resolved`, each vendored source tree, each model in `ModelRegistry`, the bundled fonts, and the website's direct npm dependencies, plus the website lock's package count by license. Each listed license SHALL match the component's upstream license at the pinned version.

#### Scenario: Component license matches upstream
- **WHEN** a reviewer compares a row of the list with the component's LICENSE file at the pinned tag or commit
- **THEN** the license named in the row is the license in that file

#### Scenario: New dependency
- **WHEN** a later change adds a pinned dependency
- **THEN** that change adds its row to LICENSING.md, and to About's acknowledgements when it ships in an app bundle

### Requirement: Nested code and build tools named
LICENSING.md SHALL say that code nested inside a listed component is covered by that component's own notices, naming FluidAudio's `ThirdPartyLicenses/` and mlx-swift's `ACKNOWLEDGMENTS.md`, and that build-only tools and the consolidated third-party notices belong to the release pipeline change.

#### Scenario: Nested notices pointed to
- **WHEN** a reader looks for the license of code bundled inside FluidAudio or mlx-swift
- **THEN** LICENSING.md points to `ThirdPartyLicenses/` and `ACKNOWLEDGMENTS.md` in those components

### Requirement: Contribution rule
The repository root SHALL contain `CONTRIBUTING.md` stating that issues are welcome, that pull requests are accepted only under a contributor license agreement the owner provides, and that until one is published the project accepts issues only.

#### Scenario: Pull request before a CLA exists
- **WHEN** someone opens a pull request before the owner publishes a contributor license agreement
- **THEN** CONTRIBUTING.md has told them it will be closed and pointed them to the issues page
