# Spec Delta: website

## Purpose

Defines the Halo website: its pages, copy, design, build and checks.

## ADDED Requirements

### Requirement: Footer states the license
The website footer SHALL carry the line "Copyright 2026 CSK Venture Holdings, Inc." and SHALL state that Halo is licensed by CSK Venture Holdings, Inc. under the PolyForm Small Business License 1.0.0, free for organizations below its thresholds (fewer than 100 people, less than 1,000,000 USD (2019) revenue), that the Terms of Service allow personal use, and that larger organizations need a commercial license. It SHALL link LICENSING.md on GitHub in a new tab that says so. No page or source in site-check's scope SHALL contain the phrase "open source".

#### Scenario: Footer link
- **WHEN** `make site-check` runs on the built site
- **THEN** the footer's Licensing link is under the repository URL, opens in a new tab with `rel` containing `noopener`, and no banned phrase is found

#### Scenario: Footer at phone and desktop width
- **WHEN** the features page footer is viewed at 390 and 1440 px in light and dark
- **THEN** the license sentence wraps inside the footer grid with no horizontal scroll, the new-tab arrow follows "Licensing", and nothing in it is gold
