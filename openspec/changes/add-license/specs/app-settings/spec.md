# Spec Delta: app-settings

## Purpose

Defines the Settings window and its panes, including About.

## MODIFIED Requirements

### Requirement: Advanced and About

Advanced SHALL open Diagnostics, copy the diagnostics report and state that logs stay on this Mac and contain no dictated or written text. About SHALL show a "Copyright 2026 CSK Venture Holdings, Inc." line in its License section, and SHALL show the version and build, the thick mark at 64 pt, and each registry model's license and attribution including the S1-mini naming clause. About SHALL show a License section (a "Copyright 2026 CSK Venture Holdings, Inc." line, then the license line naming CSK Venture Holdings, Inc. as licensor)  stating that Halo is licensed under the PolyForm Small Business License 1.0.0, that it is free for organizations with fewer than 100 people and less than 1,000,000 USD (2019) revenue in the prior tax year, that the Terms of Service also allow personal use (the license itself grants no personal-use purpose), and that larger organizations need a commercial license, with a "License text on GitHub" control that opens `LICENSE` and a "Free use and commercial licenses on GitHub" control that opens `LICENSING.md`. About's acknowledgements SHALL name the bundled fonts and each Swift package pinned in `Package.resolved` or vendored source tree that is linked into an app bundle, each with the license LICENSING.md lists for it. Source, issues, license text and licensing SHALL open in the browser and SHALL say so.

#### Scenario: Browser control

- **WHEN** the user looks at View source on GitHub
- **THEN** the control shows an arrow and its accessibility hint says it opens in the browser

#### Scenario: Open the license from About

- **WHEN** the user clicks "License text on GitHub"
- **THEN** the browser opens the repository's LICENSE file, and the control shows the outward arrow and has the hint "Opens in your browser"

#### Scenario: Thresholds without leaving Halo

- **WHEN** the user reads the License section offline
- **THEN** its line states "fewer than 100" and "1,000,000 USD (2019)" and that larger organizations need a commercial license

#### Scenario: Acknowledgements match the pins

- **WHEN** About lists mlx-swift
- **THEN** it says "MIT license.", matching the LICENSE at the pinned tag 0.31.4, and GRDB, SQLCipher, swift-crypto, EventSource and Swift Numerics are listed with the licenses LICENSING.md gives them, and swift-asn1, which no app bundle links, is not listed
