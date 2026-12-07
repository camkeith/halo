# Spec Delta: website

## Purpose

Defines the Halo website: its pages, copy, design, build and checks.

## ADDED Requirements

### Requirement: Footer states the license
The website footer SHALL carry the line "Copyright 2026 CSK Venture Holdings, Inc.", state the license and its thresholds, say the Terms allow personal use and larger organizations need a commercial license, and link LICENSING.md on GitHub in a new tab. No page in site-check's scope SHALL contain the phrase "open source".

#### Scenario: Footer link
- **WHEN** `make site-check` runs on the built site
- **THEN** the footer's Licensing link is under the repository URL, opens in a new tab with `rel` containing `noopener`, and no banned phrase is found

#### Scenario: Footer at phone and desktop width
- **WHEN** the features page footer is viewed at 390 and 1440 px in light and dark
- **THEN** the license sentence wraps inside the footer grid with no horizontal scroll, the new-tab arrow follows "Licensing", and nothing in it is gold
