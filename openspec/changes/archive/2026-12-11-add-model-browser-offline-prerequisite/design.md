## Context

The Model Browser proposal assigns ownership of the shared Offline preference to Model Browser. This prerequisite uses its proposed `network.offline` key and port of the admission policy for installed Halo's existing managed downloads. The live app already has one `ResourceCoordinator` backed by a `ModelStore` and a Hub file source.

## Goals

- Read the saved choice before creating download producers. Privacy settings writes through that same owner.
- Preserve existing model identity, disk checks, file verification, staged resume, and explicit local model actions.
- Exercise the policy and real Hub client with deterministic test transports. Keep any future Ask Web integration on the same guarded boundary.

## Scope

Model discovery and preflight, owner-installed models, Ask Web provider integration, external link handling, and an activity ledger remain in their own changes.

## Decisions

1. The app owns the settings object for its lifetime. The coordinator and store receive its policy explicitly. Capture the grant when the owner or an existing automatic trigger requests the download.
2. Carry the same grant through the queue, Hub requests, permitted redirects, and staging promotion. Revocation invalidates earlier attempts after Offline is turned off. The queue persists paused state and requires explicit resumption.
3. Recheck admission after waiting for other work and before a Re-download starts removing files. If removal has already started, the old grant cannot authorize the replacement transfer.
4. Keep the existing Hub cache and file-handling behavior. The policy port preserves its exact per-attempt redirect checks and uses an ephemeral URL session without stored credentials or cookies.

## Verification

Check the scoped product claim against the bundled and website policy text before shipping. Verify startup with saved Offline, model queue persistence, and both legacy and queued download routes using synthetic data. Use the existing visual conventions for the Privacy row.
