# Add the release pipeline

## Why

Halo builds and tests without an Apple team, but an ad hoc Release build is not a shippable app. The current library uses an interim Application Support root and login-keychain keys. The app and its two services do not verify each other's signing identity. There is no notarized installer, authenticated update channel, or complete set of shipped notices. Synthesis §10 row 24 closes these gaps without making Apple credentials a prerequisite for contributing or running PR checks.

## What Changes

- Add a separate Developer ID distribution configuration and an owner-approved, versioned release lane. Export the Hardened Runtime app and nested code, notarize and staple the app, then sign, notarize and staple a plain drag-install DMG. Maintain the credential-free build and smoke lanes.
- Provision the protected app group and app-only data protection keychain access. Move the interim library and installed models on first launch without data loss or fallback to an unprotected location. Finish the local recovery-key setup and restore path for shipping.
- Authenticate both directions of Halo's app-to-service XPC connections with exact production identities. Keep Debug isolated and keep database keys and model paths out of the service contract.
- Ship Sparkle 2.10.1 with signed feed and DMG, default-on automatic checks with an opt-out, a manual check online, and no update traffic while Offline. Publish immutable DMGs via GitHub Releases and promote the signed GitHub Pages appcast only after readback and QA.
- Carry forward the root LICENSE work and ship exact third-party notices in the app and DMG. Reconcile Terms, Privacy Policy, About, README and website claims to the candidate and counsel approval before public distribution.

## Capabilities

- `release-pipeline`: signed distribution, shipping storage and XPC identity, update policy, and publication gates. It supersedes the interim rules in `add-local-store` only for the distribution configuration; its test and dev paths remain supported.

## Out of scope

Mac App Store, app sandboxing, Intel, delta updates, beta channels, custom DMG styling, telemetry, model bundling, cloud recovery or sync, commercial license or CLA drafting, and new external XPC entry points (`add-external-surfaces`). This change does not implement missing v1 features, substitute for the row 3 toolchain upgrade or row 25 nightlies, or authorize any preview or public release.

## Dependencies and impact

Rows 9 and 2 (`add-local-store`, `add-dev-signing`) are in the baseline. See Design / Integration for pinned licensing and Terms work, the shared Offline policy handoff and feature-store landing order. Engineering can implement against synthetic fixtures before credentials arrive. Protected storage, signed installer, updates and public release require owner-provisioned capabilities and real candidate evidence. Row 25 and v1 QA gate publication, not initial pipeline development.
