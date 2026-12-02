# Proposal: add-dev-signing

## Why

Every Halo build today is signed ad hoc (`CODE_SIGN_IDENTITY = "-"`), so its designated requirement is a bare `cdhash`. Each rebuild changes the cdhash, and macOS TCC drops every grant (Microphone, Accessibility, Input Monitoring) on the next build. The next two changes need those grants to persist across rebuilds: `add-permissions-onboarding` (synthesis section 10, change 6) and `add-dictation` (change 7). Without stable grants, every rebuild means granting the permissions again by hand. Debug builds also share the Release bundle id, so a Debug run fills, and can evict, the Release Core ML cache of `HaloSpeech` (gap-runtime-process-topology section 5.5 item 6).

This change is row 2 of the synthesis change list: "stable development signing identity, Debug bundle id `io.github.camkeith.halo.dev`, Debug-only library-validation exception if still needed, TCC grants survive rebuilds". It depends only on `add-app-scaffold` (merged).

The synthesis lists the gate "Apple Development certificate (free or paid account)". On 2026-12-02 the lead proved on the dev Mac, without admin rights or a GUI prompt, that a self-signed code-signing identity in a dedicated keychain signs with a stable designated requirement (`identifier "<id>" and certificate leaf = H"<sha1>"`). This change therefore has **no owner gate** (design.md D1), and it updates the synthesis row to say so.

## What Changes

- **New `Scripts/dev-signing.sh`, with the make targets `make dev-signing` and `make dev-signing-remove`.**
  - `make dev-signing` creates, or reuses, a self-signed code-signing identity named "Halo Local Development". The identity lives in a dedicated keychain in `~/Library/Developer/HaloDevSigning/`, outside the repository. The keychain password is random and kept in a mode 0600 file in that mode 0700 folder.
  - The target appends the keychain to the user keychain search list and keeps every existing entry in its order. It prints the search list before and after the change.
  - It never touches the login keychain's contents, the default keychain or trust settings, and needs no admin rights. Running it again changes nothing.
  - `make dev-signing-remove` restores the search list and deletes the keychain and its folder.
- **Debug builds sign with that identity when it is installed.** `make build` and `make test` call the script for the Debug configuration. The script unlocks the keychain and prints the certificate's SHA-1, and xcodebuild receives it as `CODE_SIGN_IDENTITY=<sha1>`.
  - With no identity installed (CI runners, any other Mac) and for Release builds, signing stays ad hoc without any change to the command.
  - An installed but broken identity fails the build and says how to fix it, so a build never falls back to ad hoc silently and drops the TCC grants.
- **Debug bundle ids:** `io.github.camkeith.halo.dev`, with the services at `io.github.camkeith.halo.dev.speech` and `io.github.camkeith.halo.dev.llm` and the hosted tests at `io.github.camkeith.halo.dev.tests`. Release ids are unchanged and stay permanent.
  - The XPC service names follow the app's id at run time, so no Swift code changes.
  - The model store root does not move: it is spelled from the `HaloLog.subsystem` constant, not from the bundle id, so the installed models are reused as they are.
  - Debug `HaloSpeech` gets its own Core ML cache and compiles Ultra once under the new id (design.md D6).
- **Library validation (measured, design.md D7):** a self-signed identity has no Team ID, so library validation rejects even Xcode's own `Halo.debug.dylib`. The existing Debug-only `com.apple.security.cs.disable-library-validation` entitlement on the app therefore stays, and so does lint guard 4, which keeps it out of Release. The services need no exception because they load no non-system library.
- **Smoke check:** `make smoke` takes the configuration.
  - Check 2 expects the Debug or Release ids.
  - A new check 13 (`signing-identity`) requires one signer across the app and both services: either all ad hoc, or all signed with the same certificate leaf under the designated requirement `identifier "<id>" and certificate leaf = H"<sha1>"`. It also requires Release to be ad hoc until `add-release-pipeline` introduces Developer ID signing.
- **Synthesis:** row 2's gate becomes "none" with the dated lead decision. R1 and executive summary item 9 stop listing stable TCC grants for development builds as blocked by the Apple Developer Program.
- **Docs:** README.md (build steps, signing, Debug ids), CLAUDE.md (status, architecture rows, make targets, rules), `Packages/HaloCore/CLAUDE.md` and `Packages/HaloML/CLAUDE.md` (the ids that services and the Core ML cache use in Debug).

## Capabilities

### New Capabilities

- `dev-signing`: how a developer Mac gets, uses and removes a stable local signing identity for Debug builds, how secrets are handled, and how builds fall back to ad hoc.

### Modified Capabilities

- `build-system` (from `add-app-scaffold`): MODIFIED "Signing posture" (Debug signed with the local identity when installed, otherwise ad hoc; Release ad hoc until `add-release-pipeline`) and "Make is the command interface" (adds `dev-signing` and `dev-signing-remove`). ADDED: separate Debug bundle ids, the Debug-only library-validation exception and the one-signer smoke check.
- `xpc-services` (from `add-app-scaffold`): MODIFIED "Two embedded services" (the layout scenario names the Debug `.dev` ids and the Release ids; the app reaches its services by names derived from its own id).
- `model-store` (from `add-model-store`): MODIFIED "Debug install trigger" (the stored-preference scenario names the app's own defaults domain, `io.github.camkeith.halo.dev` in Debug).

`openspec/specs/` is empty today. The MODIFIED deltas need their base requirements there, so this change is archived after `add-app-scaffold` and `add-model-store` (tasks.md "Workflow follow-up").

## Out of scope (deferred, with the change that owns each)

- **Developer ID signing, notarization, secure timestamps, the DMG, Sparkle, provisioning profiles, app group and keychain access groups, and peer code-signing requirements on the XPC connections:** `add-release-pipeline` (change 24). Release builds stay ad hoc until then.
- **Requesting, checking or resetting any TCC permission, and the onboarding UI:** `add-permissions-onboarding` (change 6). This change proves that grants will persist by checking the designated requirement and never triggers a prompt (design.md D11).
- **An Apple Development certificate:** not needed (D1). If the owner later wants one, switching to it changes the leaf hash once and resets Debug TCC grants once (open question 2).
- **A distinct Debug display name such as "Halo Dev"** for System Settings rows: open question 1, owned by `add-permissions-onboarding`.
- **Warm-child Core ML compiles and cache watching:** add-speech-service open question 3.
- **Deleting the Core ML cache that earlier Debug builds left under the Release service id:** left in place (D6).
- **Signing for Xcode GUI builds:** builds go through `make` (CLAUDE.md section 5). A build started from the Xcode GUI signs ad hoc (K1).
- **No UI:** this change adds no screen, so it has nothing to render offscreen.

## Dependencies

- `add-app-scaffold` (merged): `project.yml`, the Makefile, `App/Halo-Debug.entitlements`, lint guard 4 and the smoke check.
- **No owner gate.** No Apple account, no admin rights, no trust settings. `make dev-signing` is run for real on the dev Mac in the acceptance tasks (the owner authorized unattended setup) and is left installed.

## Impact

- **New:** `Scripts/dev-signing.sh`.
- **Modified:** `Makefile` (the targets `dev-signing` and `dev-signing-remove`; the signing identity in `build` and `test`; `CONFIG` passed to `smoke`), `project.yml` (Debug `HALO_BUNDLE_ID`), `Scripts/smoke-check.sh` (configuration argument, check 2 and check 13), `docs/research/00-synthesis.md` (row 2 gate, R1, summary item 9), README.md, CLAUDE.md, `Packages/HaloCore/CLAUDE.md`, `Packages/HaloML/CLAUDE.md`.
- **No Swift source, entitlements, CI workflow or package manifest changes. No new dependencies.** The script uses only `/usr/bin/security`, `/usr/bin/openssl` (LibreSSL, part of macOS) and `/usr/bin/codesign`.
- **Outside the repository, on a Mac where `make dev-signing` ran:**
  - `~/Library/Developer/HaloDevSigning/` (the keychain and the password file).
  - One appended entry in the user keychain search list.
  - A new Core ML cache folder `~/Library/Caches/io.github.camkeith.halo.dev.speech/` on the first Debug launch.
- **Network:** none.
