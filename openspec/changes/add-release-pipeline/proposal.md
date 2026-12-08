# Add the release pipeline

## Why

Halo builds and tests without an Apple team, but an ad hoc Release build is not a shippable app. The current library uses an interim Application Support root and login-keychain keys. The app and its two services do not verify each other's signing identity. There is no notarized installer, authenticated update channel, or complete set of shipped notices. Synthesis §10 row 24 closes these gaps without making Apple credentials a prerequisite for contributing or running PR checks.

## What Changes

- Add a separate Developer ID distribution configuration and an owner-approved, versioned release lane. Export the Hardened Runtime app and nested code, notarize and staple the app, then sign, notarize and staple a plain drag-install DMG. Maintain credential-free build and smoke lanes.
- Provision protected storage and app-only data protection keychain access. Relocate eligible interim library and model data without an unprotected fallback. Adapt the shared recovery gate to Distribution, preserving prior confirmation and validating the library before replacing keys. `add-notes-vault` is the recommended first owner, pending OD3.
- Authenticate both directions of Halo's app-to-service XPC connections with exact production identities. Keep Debug isolated and keep database keys and arbitrary filesystem paths out of the service contract.
- Ship Sparkle 2.10.1 in Distribution only, requiring signed feed and enclosure verification before extraction without a timed exception. Disclose GitHub contact before the first request and prevent updater traffic through the shared Offline policy. The first-contact interaction, labeled online manual checks after opt-out and `add-model-browser` as the first Offline owner are recommendations pending OD7. Verify and approve the exact production bytes before owner-authorized promotion.
- Carry forward approved root LICENSE work and ship exact third-party notices in the app and DMG. Reconcile Terms, Privacy Policy, About, README and website claims to the candidate and counsel approval before public distribution.

## Capabilities

- Added: `release-pipeline`, for signed distribution, shipping storage and XPC identity, updates and publication gates.
- Modified: none. After `add-local-store` is archived, a separate MODIFIED-only change scopes the interim root, login-keychain and interim recovery requirements to Debug and ad hoc Release, preserves test-host no-write behavior and routes Distribution to `release-pipeline`.

## Out of scope

Mac App Store, app sandboxing, Intel, delta updates, beta channels, custom DMG styling, telemetry, model bundling, cloud recovery or sync, commercial license or CLA drafting, and new external XPC entry points (`add-external-surfaces`). This change does not implement missing v1 features, substitute for the row 3 toolchain upgrade or row 25 nightlies, or authorize any preview or public release.

## Dependencies and impact

Rows 9 and 2 (`add-local-store`, `add-dev-signing`) are in the code baseline. Design / Integration records the provisional store train and the single owners for migrations and G0. This change consumes shared Offline and recovery, not duplicate controls or markers. First implementation is recommended for `add-model-browser` pending OD7 and `add-notes-vault` pending OD3, respectively. Prepare credential-free fixtures in parallel. Protected storage, signed installer, updater enablement and publication require approved capabilities and real candidate evidence. Row 25 and v1 QA gate publication, not initial pipeline development.
