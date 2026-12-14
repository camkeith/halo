# Release Pipeline

## Purpose

Distribute Halo directly with a verified installation and update path, preserving local data and stable identities across releases.

## ADDED Requirements

### Requirement: Distribution identity and release inputs
Halo SHALL archive a separate Developer ID Application distribution build for Apple silicon and macOS 26.0 or later, with Hardened Runtime, preserved production app and XPC identifiers, library validation, and no Debug entitlements or compiled test entry points. Sparkle SHALL link and embed only in Distribution Halo.app. The release lane SHALL bind one stable semver tag, exact commit and monotonically increasing build across the app, services and update metadata.

#### Scenario: Credentials are not available
- **WHEN** a contributor or PR runs normal build, smoke and unit-test lanes without a Team ID, keys or profiles
- **THEN** those lanes remain usable, Sparkle is not linked or embedded there or in either Halo service, and the non-shipping products cannot pass Distribution verification.

#### Scenario: A build reservation is replayed
- **WHEN** the same tag and commit are retried with the reserved build number
- **THEN** the reservation remains unchanged and a mismatched commit or non-increasing new build is rejected.

### Requirement: Local signed release
Until the protected Distribution lane is authorized, Halo SHALL offer one maintainer command that signs a plain Release build with Developer ID, notarizes and staples it and its disk image, and publishes nothing. All Developer ID signing of Halo's bundles and all notarization SHALL go through one implementation each, and the command's output SHALL NOT be accepted for promotion.

#### Scenario: The maintainer builds a signed disk image
- **WHEN** the maintainer runs the local release command with a team, a Developer ID identity and a notary keychain profile
- **THEN** the app and both services carry the same version and are checked for the Release layout, team, Hardened Runtime, secure timestamp and allowed entitlements before anything is uploaded
- **AND** the app and the image are each accepted by Apple, stapled and read back mounted with the third-party notices, and the only upload is to Apple's notary service.

#### Scenario: Credentials are missing
- **WHEN** the team, the identity or the notary profile is not supplied
- **THEN** the command stops before building or submitting, and the ordinary Release build still succeeds signed ad hoc.

#### Scenario: A submission is rejected or interrupted
- **WHEN** Apple rejects a submission, or the run stops after the app was accepted
- **THEN** no unstapled or unverified image is presented as finished, the error names the submission without printing credentials, and a retry in the same directory does not submit the accepted app again.

### Requirement: Protected shipping storage
Distribution Halo SHALL use profile-authorized storage without an interim fallback. The app alone SHALL open encrypted stores and use the app-only, non-synchronizable `AfterFirstUnlockThisDeviceOnly` data protection keychain access group. Services SHALL use the approved model access topology without the library-key grant.

#### Scenario: Protection and backup policy
- **WHEN** Halo prepares to write sensitive files and rechecks after relocation or relaunch
- **THEN** actual file modes and specified Class A settings match policy; `halo.db`, `recovery.bin` and encrypted attachments are backup eligible, `Audio/`, `Staging/`, `Exports.tmp/`, `Models/` and audio-key and voice stores are excluded, and settled heard text follows the user's setting.

#### Scenario: Container, profile or protection fails
- **WHEN** Distribution cannot resolve or protect its authorized storage, or a required key or protected file is inaccessible
- **THEN** it fails closed or defers the affected work until unlock, with no unprotected write, fallback to Application Support or creation of a replacement empty library.

#### Scenario: Both services load installed models
- **WHEN** profile-backed speech and LLM services resolve approved installed model files
- **THEN** they verify and read the models without prompts, their attempts to read the app's library keys fail, and the app is the only process that opens encrypted databases.

### Requirement: Recoverable one-time relocation
Distribution Halo SHALL stage and verify eligible interim data before durable activation and before enabling affected writers, preserve committed writes and recoverable staged recordings, and neither follow unowned links nor overwrite an existing destination. It SHALL separately verify models without trusting old stamps. The source SHALL NOT be retired without an owner-approved policy. Recommended pending OD3: require explicit authority after verified reopen to retire source data or key items.

#### Scenario: Preserve recording backup exclusions during staging
- **WHEN** the private stage creates an Audio or Staging directory for inventoried recordings
- **THEN** it sets and verifies that directory's backup exclusion before copying any recording into it
- **AND** it verifies the exclusions before returning the snapshot, discards a failed stage, and keeps the database and recovery envelope eligible for backup.

#### Scenario: Restart an interrupted private staging process
- **WHEN** a process exits during an encrypted copy and a retry holds both the source lease and its private workspace lease
- **THEN** it rebuilds only a recognized incomplete stage bound to that source and workspace, verifies the new snapshot and publishes the completed stage without replacing an existing destination
- **AND** an unrecognized directory, unsafe entry, changed identity or held lease stops the operation without retiring the source, a completed stage or an active library.

#### Scenario: Recognize a verified private snapshot after publication
- **WHEN** a private stage was published normally or the copying process exited immediately after publication
- **THEN** a reader holding the source, workspace and ready directory leases can recognize the sealed snapshot only while its source generation, owned directories and verified ciphertext still match
- **AND** recognition leaves verified files, ambiguous or unsealed destinations and interrupted wrappers intact and does not activate a library.

#### Scenario: Reopen a privately placed library before activation
- **WHEN** a synthetic destination has a sealed snapshot and its installed database and audio keys verify against the intended library
- **THEN** placement syncs its files and directories, moves the snapshot to the fixed destination without overwriting and syncs both affected parents
- **AND** a restart after the move resumes only the same sealed placement with its original source generation and verified keys. Failed verification, a failed barrier or a conflicting destination cannot authorize writers, change the original or publish an activation receipt.

#### Scenario: Publish the private activation receipt last
- **WHEN** a synthetic destination has finished verified placement and its required barriers
- **THEN** activation publishes an owner-only authenticated `storage-layout-v1` receipt without replacement, verifies its directory and device syncs, and returns the selected library only on success
- **AND** after receipt publication a retry validates the same receipt, destination and installed key pair without consulting the source. Foreign or invalid receipts remain intact and cannot select a library.

#### Scenario: Private activation pins the installed pair
- **WHEN** a synthetic activation selects or publishes a destination
- **THEN** the operation holds one completed database and audio key generation through the final receipt barrier, and an interrupted replacement preserves the last completed generation
- **AND** locked, absent or stale authority stops activation before source access or writer construction. Competing replacement cannot change the pinned pair.

#### Scenario: Recognize an activated private library after a mount renumbering
- **WHEN** a private activation receipt is issued for an APFS volume and later opened with a different mount device number
- **THEN** the same volume, original parent, library, database and receipt authenticate under the installed pair, without reading the old source or reissuing the receipt
- **AND** a different volume, substituted object or unavailable required identity is refused. An older private receipt is accepted only when its original mount-local binding still verifies.

#### Scenario: Interrupted migration with a nonempty WAL
- **GIVEN** a quiescent legacy library with committed WAL rows and an incomplete recording journal
- **WHEN** migration is interrupted after staging or key writes and retried
- **THEN** the source remains intact, the destination activates once with committed rows and recoverable frames, and no data or derived records are duplicated.

#### Scenario: An incomplete model sits beside a valid library
- **WHEN** a library and mixed complete, corrupt and partial model files are relocated
- **THEN** the library remains intact, only fully verified models become ready, and repair or explicit resume uses the existing model store.

#### Scenario: Legacy ACL denies access or space runs out
- **WHEN** migration cannot read a legacy key or stage the full library
- **THEN** it stops with a retry or recovery path, leaving the original usable by its original app and no active partial destination.

### Requirement: User-held recovery key
Distribution Halo SHALL consume and preserve the single envelope-bound recovery gate once integrated. The dependent write/import path SHALL wait for the owner-approved recovery policy; it SHALL NOT bypass the gate or add a second prompt or marker. Distribution SHALL use neither escrow nor a plaintext recovery archive. Recommended pending OD3: `add-notes-vault` owns the first implementation, and read and Forget remain available without confirmation.

#### Scenario: A confirmed library is relocated
- **WHEN** a confirmed library is relocated to protected storage
- **THEN** confirmation remains valid without another prompt. After durable confirmation, only the confirmed destination pending item is deleted, idempotently; `recovery.bin` remains and retained source items are disclosed.

### Requirement: Read-only validation before key replacement
Distribution Halo SHALL verify both candidate keys against a consistent read-only copy of the intended library before committing DP items. It SHALL NOT use ordinary mutable store open for validation. The key pair SHALL be recoverable as a unit on interruption.

#### Scenario: Restore on another Mac
- **GIVEN** an actual backup with encrypted notes and attachments but without excluded audio/models, the saved recovery key and no device keys
- **WHEN** the owner restores on a new Mac
- **THEN** the verified protected key pair opens the backed-up library and attachments despite missing excluded files.

#### Scenario: Authenticated envelope for a different library
- **WHEN** an otherwise valid envelope/key pair does not open the intended library, the secret is wrong, or the user cancels validation
- **THEN** no source, destination or pre-existing key item is changed.

#### Scenario: Key or confirmation write is interrupted
- **WHEN** the process is interrupted between key writes, durable confirmation or pending-item removal, or the keychain is locked
- **THEN** no mixed key pair is exposed or mistaken for an empty library, a locked keychain is not treated as missing, and retry can finish the verified pair and idempotent pending cleanup without re-prompting for a durable confirmation.

### Requirement: Authenticated Halo XPC peers
Production app and Halo XPC services SHALL enforce OS peer signing requirements before serving any message, including on reconnect. Requirements SHALL identify the trusted Developer ID team and exact peer identifier; Debug and test policies SHALL be unavailable in Distribution.

#### Scenario: A same-team process has the wrong identifier
- **WHEN** it, an unsigned peer, or a wrong-team peer attempts to connect in either direction
- **THEN** admission fails before ping or request processing and diagnostics contain only failure codes.

### Requirement: Notarized installation artifacts
The pipeline SHALL verify Developer ID, profiles and entitlements of the export and nested code, notarize and staple the app, then sign, notarize and staple the final DMG. The installer SHALL contain only the approved app, drag-install link and notices, with no model weights, credentials or development payloads.

#### Scenario: Clean quarantined install without network
- **WHEN** a user installs the final stapled DMG on supported Apple silicon without network access or developer tools
- **THEN** Gatekeeper accepts the image and copied app, the app launches from Applications, and both authenticated services perform real ASR and LLM work using approved preinstalled models.

#### Scenario: A helper or ticket fails verification
- **WHEN** nested code is ad hoc, carries a forbidden entitlement, or either notarization receipt or staple is missing or invalid
- **THEN** Distribution verification fails even if packaging succeeded.

### Requirement: Signed stable updates
Distribution SHALL use pinned Sparkle with a fixed HTTPS `SUFeedURL`, `SUPublicEDKey`, `SURequireSignedFeed=YES`, `SUVerifyUpdateBeforeExtraction=YES`, numeric `SUSignedFeedFailureExpirationInterval=0` and `SUAllowsAutomaticUpdates=NO`. Production SHALL NOT accept a runtime feed override. A signed full DMG and correctly signed feed SHALL be required without time-based fallback. Items SHALL use immutable per-tag URLs and matching minimum OS, architecture, version, build and length.

#### Scenario: Prior signed install updates
- **WHEN** the pinned client starts and a signed predecessor receives a later approved build on the staging feed
- **THEN** the client verifies the feed and enclosure before installation and preserves applicable TCC grants, library data and model readiness.

#### Scenario: Bad feed with valid newer enclosure
- **WHEN** the feed is unsigned, modified or signed by a wrong key but carries an otherwise valid newer DMG, on first failure or after a recorded failure more than 20 days old
- **THEN** the feed is rejected with no replacement installed.

#### Scenario: Signed feed with mismatched enclosure
- **WHEN** the enclosure bytes do not match the signature even though the feed is valid
- **THEN** the client rejects the update before extraction and the current app remains available.

### Requirement: User-controlled update network traffic
Distribution SHALL disclose before first contact that update checks contact GitHub and expose the request/IP. It SHALL wait for the owner-approved first-contact policy and known shared Offline state before starting the updater. It SHALL NOT automate installation, silently download enclosures, profile users or collect telemetry. Debug and tests SHALL NOT contact production.

#### Scenario: First run is Offline or the approved first-contact policy is not satisfied
- **WHEN** Halo is Offline or the owner-approved first-contact policy does not permit a startup request
- **THEN** startup sends no updater requests. Under the recommendation pending OD7, that includes a first-use choice not yet made or automatic checks declined.

#### Scenario: Automatic checks are off but Halo is online
- **GIVEN** OD7 approves the recommended explicit first-use choice, automatic opt-out and labeled online manual checks
- **WHEN** a user who turned off automatic checks selects the labeled manual action while online
- **THEN** only the requested check runs without re-enabling the schedule, even after restarting or returning from Offline.

### Requirement: Offline updater admission
The updater SHALL honor the shared Offline policy by blocking all checks, downloads, retries, redirects and related fetches while Offline, without changing the saved automatic-check preference.

#### Scenario: Offline while a transfer is active
- **WHEN** Halo goes Offline during a paused feed response or an active enclosure transfer
- **THEN** traffic closes or quiesces, verified by on-device byte and connection observation, with no retries/redirects or new requests; any manual check action states why it is unavailable.

### Requirement: Owner-approved promotion
Publication SHALL bind the protected tag, final source/build, production trust settings, final stapled DMG digest and signed feed digest to QA and approval. It SHALL verify those exact production bytes before publication; staging trust alone SHALL NOT count. Changed inputs SHALL require renewed approval and affected checks. Credentials SHALL remain isolated from PRs and nightlies.

#### Scenario: Candidate changes after approval
- **WHEN** the source, build, embedded feed/key, DMG digest or signed feed digest differs from the approved binding
- **THEN** the changed candidate cannot publish until its affected checks and approval are renewed.

### Requirement: Immutable generation-checked publication
Assets SHALL be immutable and verified by readback before feed promotion. The publisher SHALL compare the expected live generation and high-water build under the promotion lock before promoting or restoring a feed.

#### Scenario: Upload succeeds but readback differs
- **WHEN** served asset length or digest differs
- **THEN** the existing feed remains live, same-tag bytes are not overwritten and the candidate is not promoted.

#### Scenario: An older attempt races a newer promotion
- **WHEN** the live generation or build watermark has advanced since the expected state was recorded
- **THEN** stale promotion or rollback refuses to replace the live feed.

#### Scenario: Pipeline is green but release gates are incomplete
- **WHEN** row 25, any applicable canonical product G0 cell, updater noninterference, base-chip evidence, feature QA or approved legal/copy evidence is missing
- **THEN** no public release or download claim is promoted; a policy-forbidden hardware cell is recorded as inapplicable, not passed.

### Requirement: Third-party notices in the app and the image
The full third-party license texts SHALL be inside the app, opened from About without a network request, as well as in the disk image. They SHALL match the locked sources, and a build whose copy is missing or stale SHALL NOT be signed for release.

#### Scenario: The disk image is ejected
- **WHEN** a user has copied Halo to Applications and ejected the image
- **THEN** Settings › About › Third-Party Licenses still shows the full texts.

#### Scenario: A dependency changes after the notices were written
- **WHEN** a package pin or a vendored license no longer matches the bundled third-party notices
- **THEN** the project checks fail and name the entry, and the local release command stops before signing.

### Requirement: Licensing and truthful release copy
The candidate SHALL include the owner-approved root license and applicable notices with offline access from About and the DMG. Canonical legal documents, mounted app copies and rendered website SHALL describe only verified available behavior, update network details, storage and recovery accurately. If meetings ship, release copy SHALL match the approved candidate's retention and speaker-separation notice and SHALL NOT reset saved user choices.

#### Scenario: Terms require assent
- **WHEN** approved Terms require new or renewed assent
- **THEN** the candidate demonstrates approved acceptance before applicable use and does not treat installation or silent continued use alone as assent.
