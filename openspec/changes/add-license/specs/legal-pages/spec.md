# Spec Delta: legal-pages

## Purpose

Defines the Privacy Policy and Terms of Service: their canonical Markdown in `docs/legal/`, their content, and how the website and the app show them.

## MODIFIED Requirements

### Requirement: Terms of Service: use and licenses
The Terms of Service SHALL cover what Halo is; eligibility; a personal, revocable permission to use the app for the user's own personal use, not for the benefit of a business or other organization; that the source code is published on GitHub and licensed under the PolyForm Small Business License 1.0.0, linked to `LICENSE`; that use for the benefit of a company is allowed under that license when the company qualifies, and that a company that does not qualify needs a commercial license, linked to `LICENSING.md`; and third-party models and components under their own licenses with attribution matching `ModelRegistry` (Parakeet models under CC BY 4.0, "S1-mini" by "Superwhisper" under Apache-2.0 with its naming term), listed in LICENSING.md. The Terms SHALL NOT say that a license is pending, SHALL NOT grant or claim an open source license, and SHALL NOT say that every third-party notice is included with the app while only some are bundled.

#### Scenario: Attribution matches the registry
- **WHEN** the model attributions in `docs/legal/terms.md` are compared with the `license` and `attribution` fields in `Packages/HaloCore/Sources/HaloCore/Models/ModelRegistry.swift`
- **THEN** every registry model is named with the same license and credit

#### Scenario: Terms in the app and on the site
- **WHEN** the Terms are opened in Halo or on the website
- **THEN** they name the PolyForm Small Business License 1.0.0, keep the personal-use permission, name the commercial license for companies that do not qualify and link Licensing, and the links open the browser in the app and a new tab on the site

#### Scenario: No stale licensing claim
- **WHEN** `docs/legal/terms.md` is searched
- **THEN** it contains neither "until a license" nor "notices are included with the app"

### Requirement: Publisher, contact and no placeholders
Both documents SHALL name CSK Venture Holdings, Inc. as the publisher, the contracting party ("we", "us") in the Terms and the responsible party in the Privacy Policy, in place of "the Halo project", SHALL give the repository's issues page as the contact with a note that issues are public, SHALL contain no personal name, email address or postal address, and SHALL contain no bracketed placeholder, TODO or draft marker. Both SHALL open by saying Halo is not yet available and that they describe the app as designed and the website as it works today. Both SHALL name the model "S1-mini" with that exact casing wherever it is named.

#### Scenario: Parties named
- **WHEN** `docs/legal/terms.md` and `docs/legal/privacy.md` are searched
- **THEN** both name CSK Venture Holdings, Inc. and neither contains "the Halo project"
