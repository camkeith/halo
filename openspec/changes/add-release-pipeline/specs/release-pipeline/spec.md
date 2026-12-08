# Release Pipeline

## Purpose

Distribute Halo directly with a verified installation and update path, preserving local data and stable identities across releases.

## ADDED Requirements

### Requirement: Distribution identity and release inputs

Halo SHALL archive a separate Developer ID Application distribution build for Apple silicon and macOS 26.0 or later, with Hardened Runtime, preserved production app and XPC identifiers, library validation, and no Debug entitlements or test hooks. The release lane SHALL bind one stable semver tag, exact commit and monotonically increasing build number across the app, services and update metadata.

#### Scenario: Credentials are not available

- **WHEN** a contributor or PR runs the normal build, smoke and unit-test lanes without a Team ID, keys or profiles
- **THEN** those lanes remain usable, and their outputs cannot pass distribution verification.

#### Scenario: A build reservation is replayed

- **WHEN** the same tag and commit are retried with the reserved build number
- **THEN** the reservation remains unchanged, and any mismatched commit or non-increasing new build is rejected before packaging.

### Requirement: Protected shipping storage

Distribution Halo SHALL resolve a profile-authorized app group without an interim root fallback. The app alone SHALL open the encrypted library and use a non-synchronizable, device-only data protection keychain access group. Services SHALL use the group for installed models without gaining a library keychain grant. The app SHALL apply the specified file protections, backup exclusions and cipher verification before enabling affected writes.

#### Scenario: Container or profile access fails

- **WHEN** a production app cannot resolve or write its authorized container, or cannot read a required key
- **THEN** it reports storage unavailable or recovery required without writing to Application Support or creating a bogus empty library.

#### Scenario: Both services load installed models

- **WHEN** profile-backed speech and LLM services resolve a model in the shipping group
- **THEN** they can verify and read the model without prompts or keychain access, and the app remains the only process that opens Halo's encrypted databases.

### Requirement: Recoverable one-time relocation

Distribution Halo SHALL stage and verify eligible interim data before a durable one-time activation, preserve committed writes and recoverable staged recordings, and neither follow unowned links nor overwrite an existing destination. It SHALL validate model downloads separately and not trust copied verification stamps.

#### Scenario: Interrupted migration with a nonempty WAL

- **GIVEN** a quiescent legacy library with committed WAL rows and an incomplete recording journal
- **WHEN** migration is interrupted after staging or key writes and is retried
- **THEN** the source remains whole until activation, the destination opens once with the committed rows and recoverable frames, and no data or derived records are duplicated.

#### Scenario: An incomplete model sits beside a valid library

- **WHEN** an eligible library and mixed complete, corrupted and partial model files are relocated
- **THEN** the library remains intact, only fully verified models become ready, and repair or resume uses the existing model store instead of accepting invalid bytes.

#### Scenario: Legacy ACL denies access or space runs out

- **WHEN** migration cannot read a legacy key or stage the full library
- **THEN** it stops with a retry or recovery path, leaving the original usable by its original app and no active partial destination.

### Requirement: User-held recovery key

Halo SHALL support local key confirmation before first note or import and local recovery from the sealed recovery file, without cloud escrow or a plaintext recovery archive. Halo SHALL not replace keys for existing data until recovery is verified.

#### Scenario: Restore on another Mac

- **GIVEN** encrypted backup data and the confirmed user-held key but no device key
- **WHEN** the owner enters the recovery key on a new Mac
- **THEN** Halo restores the protected keychain items only after verifying the library, and an invalid key cannot replace either key or the library.

### Requirement: Authenticated Halo XPC peers

Production app and Halo XPC services SHALL enforce OS peer signing requirements before serving any message. Requirements SHALL identify the trusted Developer ID team and exact expected peer identifier; Debug and test policies SHALL be unavailable in Distribution.

#### Scenario: A same-team process has the wrong identifier

- **WHEN** it, an unsigned peer, or a wrong-team peer attempts to connect in either direction
- **THEN** admission fails before ping or other request processing and diagnostics contain only failure codes.

### Requirement: Notarized installation artifacts

The pipeline SHALL verify Developer ID and the approved profile/entitlements of the export and nested code, notarize and staple the app, then create, sign, notarize and staple the final DMG. The installer SHALL contain only the approved app, drag-install link and notices, without model weights, credentials or development payloads.

#### Scenario: Clean quarantined install without network

- **WHEN** a user installs the final stapled DMG on supported Apple silicon without network access or developer tools
- **THEN** Gatekeeper accepts the image and copied app, and the app launches from Applications and can ping both authenticated services.

#### Scenario: A helper or ticket fails verification

- **WHEN** nested code is ad hoc, carries a forbidden entitlement, or either notarization receipt or staple is missing or invalid
- **THEN** distribution verification fails even if packaging succeeded.

### Requirement: Signed stable updates

Distribution Halo SHALL use the pinned Sparkle client to require a signed HTTPS appcast and signed full DMG. Stable feed items SHALL carry immutable per-tag URLs and matching minimum OS, architecture, version, build and length.

#### Scenario: Prior signed install updates

- **WHEN** a signed predecessor installs a later approved build over the staging feed
- **THEN** the updater accepts both signatures, installs the app, and preserves applicable TCC grants, library data and model readiness.

#### Scenario: Tampered feed or enclosure

- **WHEN** a feed is unsigned, modified or signed by a wrong key, or the enclosure bytes do not match their signature
- **THEN** no replacement is installed and the current app remains available.

### Requirement: User-controlled update network traffic

Automatic update checks SHALL default on in Distribution and have an opt-out. Online manual checks SHALL remain available after opting out. The shared Offline policy SHALL suppress automatic and manual checks, update downloads, retries and any updater content fetches. Neither Debug nor tests SHALL call the production endpoint. No profiling or telemetry SHALL be sent.

#### Scenario: Launch and toggle Offline

- **WHEN** Halo launches Offline or goes Offline during a feed request or download
- **THEN** startup sends no updater traffic, active network work is cancelled or quiesced, retries and new requests stay blocked, and manual checking explains why it is unavailable.

#### Scenario: Automatic checks are off but Halo is online

- **WHEN** the user disables automatic checks and selects Check for Updates while online
- **THEN** no scheduled check runs, but the manual action can check the signed feed without re-enabling the schedule.

### Requirement: Owner-approved promotion

Publication SHALL require an authorized protected tag, exact-source QA and approval receipts, and a protected release environment with credentials isolated from PRs and nightlies. Assets SHALL be immutable and verified by readback before promotion of the signed feed.

#### Scenario: Upload succeeds but readback differs

- **WHEN** the served asset fails length or digest verification
- **THEN** the existing feed remains live, no same-tag bytes are overwritten, and the candidate is not promoted.

#### Scenario: Pipeline is green but release gates are incomplete

- **WHEN** row 25, base-chip G0, feature QA or applicable legal approval is missing
- **THEN** no public release or download claim is promoted.

### Requirement: Licensing and truthful release copy

The candidate SHALL include the owner-approved root license and applicable redistributable notices, with offline access from About and the DMG. Canonical legal documents, their app copies and website rendering SHALL describe only verified behavior as available and disclose update network details, storage and recovery accurately.

#### Scenario: Terms require assent

- **WHEN** the approved Terms require new or renewed assent
- **THEN** the candidate demonstrates the approved acceptance flow before applicable app use and does not treat installation or silent continued use alone as assent.
