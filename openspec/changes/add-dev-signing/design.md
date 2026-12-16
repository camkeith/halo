# Design: add-dev-signing

## Context

Sources, cited by section. "Synthesis" is `docs/research/00-synthesis.md`; report names drop the `docs/research/` prefix and `.md`.

| Decision input | Source |
|---|---|
| Scope: stable development signing identity, Debug bundle id `io.github.camkeith.halo.dev`, Debug-only library-validation exception if still needed, TCC grants survive rebuilds; depends on change 0; listed gate "Apple Development certificate" | synthesis section 10, row 2 |
| Debug builds signed with a stable development identity and a separate bundle id; Release signed with Developer ID later | synthesis D23; CLAUDE.md section 3 "Distribution" |
| "Sign every debug build with the same ... identity and keep the bundle ID fixed, or TCC drops grants on each rebuild"; reset with `tccutil reset <Service> <bundle-id>` | 07-macos-integration section 2 ("Development hygiene"), section 12 item "Debug builds must use a stable signing identity" |
| TCC charges checks in an embedded XPC service to the host app, so there is one TCC identity | gap-runtime-process-topology section 3; synthesis D2 |
| The Core ML (e5) cache is keyed by process name or bundle id, OS build, model path and inode; "give Debug builds their own bundle ID ... so development never evicts the user's Release cache"; XPC service bundle ids are permanent | gap-runtime-process-topology sections 0 item 7, 5.3, 5.5 item 6, section 7 rules; CLAUDE.md section 3 "Processes" |
| An ad hoc, hardened-runtime build that loads non-system libraries fails library validation ("different Team IDs"); a Debug-only `disable-library-validation` entitlement is the prescribed local workaround, with a guard that Release lacks it | gap-swift-stack-parity-integration sections 0 item 10, 10.2; add-app-scaffold design.md D10, lint guard 4 |
| Never sign with `codesign --deep`; every action is a make target | CLAUDE.md section 5; add-app-scaffold design.md D11 |
| Apple Developer Program not enrolled (R1); defaults adopted until the owner decides | synthesis R1, section 11 |
| The model store root is spelled from `HaloLog.subsystem`, "the same in the app, both services, Debug and Release" | `Packages/HaloCore/Sources/HaloCore/Models/ModelStoreLocation.swift`; add-model-store design.md D3 |
| The first Ultra compile under a new `HaloSpeech` id took 9.9 s on this Mac (11 to 59 s in research); later loads took 0.4 to 0.9 s | add-speech-service design.md D13 (task 9.1 record), K1 |

What exists today (read for this plan):
- `project.yml` signs everything ad hoc: `CODE_SIGN_IDENTITY: "-"`, `CODE_SIGN_STYLE: Manual`, `DEVELOPMENT_TEAM: ""`, `ENABLE_HARDENED_RUNTIME: YES` and `OTHER_CODE_SIGN_FLAGS: --options=runtime`. `HALO_BUNDLE_ID: io.github.camkeith.halo` is set at project level, and the targets derive `$(HALO_BUNDLE_ID)`, `.speech`, `.llm` and `.tests` from it.
- `App/Halo-Debug.entitlements` already holds `com.apple.security.cs.disable-library-validation` (scaffold D10, for the hosted test bundle), and Release uses the empty `App/Halo.entitlements`. Lint guard 4 forbids the exception in Release. The services have no entitlements file.
- `ServiceKind.serviceName(forMainBundleIdentifier:)` names a service `<Bundle.main.bundleIdentifier>.<kind>`.
- `Scripts/smoke-check.sh` hard-codes the three Release ids in check 2. The Makefile's `smoke` target passes only the app path.
- CI runs `make bootstrap`, `docs-check`, `lint`, `test-core`, `build`, `smoke` and `test` on GitHub-hosted `macos-26`.
- On this Mac (2026-12-02):
  - The user keychain search list holds only `~/Library/Keychains/login.keychain-db`.
  - `security find-identity -p codesigning` shows one expired Apple Development certificate and no valid identity.
  - The models are installed under `~/Library/Application Support/io.github.camkeith.halo/Models/FluidInference/` (Ultra and v2).
  - Earlier Debug builds left a 53 MB e5 cache in `~/Library/Caches/io.github.camkeith.halo.speech/`.
  - The Debug app has `Halo.debug.dylib` beside its stub executable. The services link no non-system dylib (`otool -L`).

## Goals / Non-Goals

**Goals**
- Debug builds on the dev Mac carry the same designated requirement on every rebuild, so TCC grants for `io.github.camkeith.halo.dev` survive rebuilds.
- Setup and removal are one idempotent make target each. They need no account, no admin rights and no GUI, and leave the login keychain, the default keychain and trust settings alone.
- CI and any Mac without the identity build exactly as before, signed ad hoc, with no flag.
- Debug and Release have separate bundle ids, and so separate TCC rows, preferences domains and Core ML caches. The installed models and the speech engine's model loading keep working unchanged.
- Release signing stays ad hoc and never sees the development identity.

**Non-Goals** (owners in proposal.md "Out of scope"): Developer ID, notarization, TCC prompts or onboarding, an Apple Development certificate, a Debug display name, cache cleanup, Xcode GUI signing.

## Decisions

### D1. A self-signed identity instead of an Apple Development certificate (lead decision, 2026-12-02)

**Decision (lead, 2026-12-02):** this change is ungated. A self-signed code-signing certificate, created locally with `openssl` and kept in a dedicated keychain, is Halo's development identity. The synthesis row 2 gate becomes "none" (task 6.1).

Evidence, all measured on this Mac (M4 Max, macOS 26.1, Xcode 26.0.1, no admin rights, no GUI prompt):
- **Lead proof (2026-12-02):** the certificate was made with `openssl req -x509` with `keyUsage=critical,digitalSignature` and `extendedKeyUsage=critical,codeSigning`, CN "Halo Local Development". It was exported to a pkcs12 file and imported into a dedicated keychain created with `security create-keychain`. That keychain was given no lock timeout and unlocked, the import used `-T /usr/bin/codesign`, and `security set-key-partition-list -S apple-tool:,apple: -s` was run on the key. Results:
  - `find-identity` shows the identity as `CSSMERR_TP_NOT_TRUSTED`.
  - `codesign -s <name>` fails, and `codesign --keychain <kc>` alone fails with "no identity found".
  - `codesign -s <SHA-1>` works once the keychain is in the user search list. It produces `flags=runtime` and `designated => identifier <id> and certificate leaf = H"<sha1>"`, and `codesign -v` passes.
- **Proposer probe (2026-12-02):** a scratch XcodeGen project (framework plus app, the same signing settings as `project.yml`) was signed by a scratch identity in a scratch keychain. The search list was restored afterwards and the scratch keychains were deleted.
  - (a) `xcodebuild ... CODE_SIGN_IDENTITY=<sha1>` signed the framework, the app, `ProbeApp.debug.dylib` and `__preview.dylib` with the untrusted identity, with exit 0 and no `--keychain` flag needed. The DR was `identifier "dev.probe.app" and certificate leaf = H"0728...581e"`, `TeamIdentifier=not set`, and `codesign -v --strict --deep` passed.
  - (b) Without `disable-library-validation`, launch failed in dyld: `ProbeApp.debug.dylib ... not valid for use in process: mapping process and mapped file (non-platform) have different Team IDs`. With the entitlement, the app ran and loaded the framework (D7).
  - (c) `/usr/bin/openssl` (LibreSSL 3.3.6, part of macOS) produced a pkcs12 file that `security import` accepted without `-legacy`, and `codesign` signed with the result. Homebrew's OpenSSL 3.6.3 comes first on this Mac's `PATH` and needs `-legacy`, so the script calls `/usr/bin/openssl` by absolute path.

Why the requirement is stable: TCC stores the designated requirement as the grant's `csreq` and checks running code against it. `identifier "<bundle id>" and certificate leaf = H"<sha1>"` names only the bundle id and the leaf certificate's hash. A rebuild changes the cdhash but neither of those, and evaluating `certificate leaf = H"..."` needs no trust chain. Task 5.2 checks this directly: build 2 must satisfy build 1's requirement under `codesign --verify -R`.

Alternative rejected: an Apple Development certificate. It needs an Apple account in Xcode. The only one on this Mac expired (`CSSMERR_TP_CERT_EXPIRED`), and renewing it is an owner action with a GUI sign-in. It would add a Team ID, which would remove the need for the library-validation exception, but nothing else this change needs.

### D2. Where the identity and its password live

| Item | Path | Mode |
|---|---|---|
| Folder | `~/Library/Developer/HaloDevSigning/` (override: environment variable `HALO_DEV_SIGNING_DIR`, an absolute path) | 0700 |
| Keychain | `<folder>/halo-dev.keychain-db` | as `security` creates it |
| Password | `<folder>/keychain-password`: 64 hex characters from `/usr/bin/openssl rand -hex 32`, no newline | 0600 |

- **One folder** holds both files, so removal deletes one folder and the scratch tests (task 2.2) can point the whole identity at a temporary folder with one variable. The folder sits outside the repository and outside `build/`, so `make clean` keeps it and it cannot be committed. `~/Library/Developer` is the per-user developer-tools area and already exists on any Mac with Xcode. `~/Library/Keychains` was rejected because macOS manages that folder, and putting a password file there would mix a plain file into it; a separate folder also keeps removal and the `HALO_DEV_SIGNING_DIR` override to one path. The parent folder's mode does not matter (both parents are 0755 on this Mac): the secrets are protected by the 0700 identity folder and the 0600 password file.
- **The certificate:** a self-signed RSA 2048 key with SHA-256 signature, valid for 3650 days, `basicConstraints=critical,CA:false`, the key usage and extended key usage from D1, and CN "Halo Local Development".
  - The private key and the pkcs12 file exist only in a `mktemp -d` folder (mode 0700, `umask 077`), which an `EXIT` trap deletes.
  - The pkcs12 export password is random and lives only in a shell variable.
- **The keychain password** is never printed, logged or passed to `make`. It reaches `security` only as a `-p` argument of the script's own `security` calls.

### D3. `Scripts/dev-signing.sh`: install, remove, identity

Bash, `set -euo pipefail`, no `set -x`. All output goes to stderr except the `identity` hash. It calls only `/usr/bin/security`, `/usr/bin/openssl`, `/usr/bin/codesign` and POSIX tools, and uses no network. Three subcommands, plus the internal `check-list` (step 4 below), which touches no keychain:

**`install`** (`make dev-signing`), idempotent:
1. Print `keychain search list before:` and the list (`security list-keychains -d user`, parsed into an array of paths by stripping the leading spaces and quotes). Refuse to continue (exit 1) if the parsed list is empty.
2. If the keychain exists:
   - It requires the password file; if the file is missing, exit 1 with the message to run `make dev-signing-remove` and then `make dev-signing`, adding that this creates a new certificate and resets Debug TCC grants once.
   - It unlocks the keychain and checks that it holds one certificate with CN "Halo Local Development" and a matching code-signing identity (`security find-identity -p codesigning <kc>` lists its SHA-1).
   Otherwise:
   - Create the folder (0700) and write the password file (0600).
   - Create the keychain (`security create-keychain -p`), set it to never lock on a timeout or on sleep (`security set-keychain-settings <kc>` with no options), and unlock it.
   - Generate the certificate (D2), import the pkcs12 with `-T /usr/bin/codesign`, then run `security set-key-partition-list -S apple-tool:,apple: -s -k <pw> <kc>` (no prompt).
   - If any step fails, remove what this run created: the keychain through `security delete-keychain` and the folder.
3. Append the keychain to the user search list only if it is absent: the new list is the step 1 list plus the keychain path, in that order (`security list-keychains -d user -s <entries...> <kc>`). `security create-keychain` may already have added it; either way it appears exactly once.
4. Re-read the list and fail (exit 1) unless every step 1 entry is still present in the same relative order and the keychain is present exactly once. The comparison is one shell function, also reachable as the internal subcommand `check-list <before file> <after file> <keychain path>` (one path per line in each file; exit 0 when the after list keeps every before entry in order and holds the keychain once, else exit 1 with a message naming the problem). Task 2.1 tests it with a dropped, a duplicated and a reordered list, because the live read-back cannot be made to fail from outside (the script calls `/usr/bin/security` by absolute path). It is the main mitigation for K2.
5. Print `keychain search list after:`, the list, and `Halo development identity: <SHA-1 uppercase> (Halo Local Development)`.

The default keychain (`security default-keychain -d user`) and the login keychain are never written. The script never calls `add-trusted-cert`, `set-keychain-settings` on another keychain, `default-keychain -s` or `login-keychain`.

**`remove`** (`make dev-signing-remove`):
- Print the list before.
- Set the list to the current entries minus the keychain, keeping their order, and refuse to write an empty list.
- Delete the keychain with `security delete-keychain` (if the file exists) and delete the folder.
- Print the list after, and a note that TCC grants for `io.github.camkeith.halo.dev` no longer match any build. The script does not run `tccutil`; the note names `tccutil reset All io.github.camkeith.halo.dev` as the owner's optional cleanup.
- When nothing is installed, it prints `no Halo development identity installed` and exits 0.

**`identity <configuration>`** (called by `make build` and `make test`):
- Prints nothing and exits 0 when the configuration is not `Debug` or when the keychain file does not exist. This is the ad hoc fallback for CI and other Macs.
- Otherwise it unlocks the keychain with the password file, checks that the keychain is in the user search list, and prints the SHA-1 of the identity (`security find-identity -p codesigning <kc>`; untrusted identities are listed without `-v`).
- If the password file is missing, the unlock fails, the keychain is not in the search list or no identity is found, it exits 1 with one line naming the problem and `run make dev-signing to repair it`. A broken identity must never fall back to ad hoc silently, because the resulting build would no longer satisfy the stored TCC requirement.

### D4. How the build passes the identity

The Makefile's `build` and `test` recipes run the script, then pass the hash only when there is one:

```make
build:
	@identity=$$(Scripts/dev-signing.sh identity $(CONFIG)) || exit 1; \
	echo "signing: $${identity:-ad hoc}"; \
	set -x; xcodebuild build $(XCODEBUILD_FLAGS) $${identity:+CODE_SIGN_IDENTITY=$$identity CODE_SIGN_STYLE=Manual}
```

(`test` does the same with `rm -rf build/Test.xcresult` first and `-resultBundlePath build/Test.xcresult`.)

- **Why on the command line:** a command-line build setting reaches every target in the build: the app, both services, the hosted test bundle, `Halo.debug.dylib` and the frameworks Xcode copies into the test host. So everything is signed by one identity. `project.yml` keeps `CODE_SIGN_IDENTITY: "-"`, `CODE_SIGN_STYLE: Manual` and `DEVELOPMENT_TEAM: ""` for every configuration, so Release and every build without an identity are unchanged.
- **`CODE_SIGN_STYLE=Manual` travels with the identity** (found in task 5.1, 2026-12-02). Swift package targets default to automatic signing, and the resource bundles Xcode builds for them (`HaloUI_HaloUI`, `swift-crypto_Crypto`, `mlx-swift_Cmlx`) then fail with `Signing for "<target>" requires a development team` as soon as a named identity reaches them from the command line. The scaffold's `CODE_SIGN_STYLE: Manual` in `project.yml` covers only Halo's own targets, so the recipe passes `CODE_SIGN_STYLE=Manual` next to the identity. Without an identity neither setting is passed, so ad hoc builds are unchanged. The D1 probe missed this because its project had no package with resources.
- **A signer switch removes the embedded services first** (found in task 5.2, 2026-12-02). On an incremental build whose only change is the signer (ad hoc to the identity or back), Xcode 26.0.1 re-signed `HaloSpeech.xpc` in `Products/Debug/` but skipped copying it into `Halo.app/Contents/XPCServices/`, so the app carried a service with the old signer. Smoke check 13 caught it (`HaloSpeech.xpc signer ... differs from Halo.app adhoc`), reproduced in both directions. The recipes therefore keep the last successful signer of each configuration in `build/DerivedData/signer-<CONFIG>` (a SHA-1 or `adhoc`, public) and, when the new signer differs, delete `Halo.app/Contents/XPCServices` before xcodebuild, which forces the copies. After the change, ad hoc to signed, signed to ad hoc and signed to signed builds each passed check 13.
- **Flags:** `OTHER_CODE_SIGN_FLAGS` stays `--options=runtime`. No `--keychain` flag is needed, because the keychain is in the search list (D1 probe (a)).
- **The keychain is unlocked on every Debug build.** After a reboot or logout, every keychain except the login keychain starts locked. A locked keychain could make `codesign` show a GUI prompt, so the unlock in `identity` comes first.
- **Alternatives rejected:**
  - An optional `#include?` xcconfig written by `make dev-signing`. It would also sign Xcode GUI builds, but it adds an xcconfig layer to `project.yml`, a generated file and a second place to look. Builds go through `make` by rule (CLAUDE.md section 5), and K1 documents the GUI case.
  - Re-signing after the build with `codesign`. That duplicates Xcode's inside-out signing and risks `--deep`-style mistakes.

### D5. Debug bundle ids

`project.yml`: `settings.configs.Debug.HALO_BUNDLE_ID: io.github.camkeith.halo.dev`, with the base value `io.github.camkeith.halo` unchanged.

| Bundle | Debug | Release (unchanged, permanent) |
|---|---|---|
| `Halo.app` | `io.github.camkeith.halo.dev` | `io.github.camkeith.halo` |
| `HaloSpeech.xpc` | `io.github.camkeith.halo.dev.speech` | `io.github.camkeith.halo.speech` |
| `HaloLLM.xpc` | `io.github.camkeith.halo.dev.llm` | `io.github.camkeith.halo.llm` |
| `HaloAppTests.xctest` | `io.github.camkeith.halo.dev.tests` | (not built in Release) |

- **All Debug builds use these ids**, with or without the identity, in CI too, so the ids depend only on the configuration and `make smoke` can check them (D8).
- **The synthesis spells the suffix `.dev`** (row 2, D23). gap-runtime-process-topology section 5.5 item 6 says `...halo.debug`; the synthesis wins (CLAUDE.md section 1).
- **XPC service names need no code change.** `ServiceKind.serviceName(forMainBundleIdentifier: Bundle.main.bundleIdentifier)` yields `io.github.camkeith.halo.dev.speech` in a Debug app, which is the embedded service's id. `HaloAppTests` runs in that test host, so the hosted ping tests resolve the same names.
- **The unified logging identity stays `io.github.camkeith.halo`** for both configurations (`HaloLog.subsystem`), so every documented `log show` predicate still works.
- **Release ids remain permanent** (CLAUDE.md section 3). Changing only the Debug id is the one-time cost described in D6.

### D6. Effects on the model store and the Core ML cache

- **Model store: no change.** `ModelStoreLocation.defaultRoot()` builds `~/Library/Application Support/<HaloLog.subsystem>/Models`. That is the string `io.github.camkeith.halo`, a constant, not `Bundle.main.bundleIdentifier`. Debug and Release therefore keep sharing one store, as add-model-store D3 decided. The installed Ultra and v2 directories are found, verified at launch and loaded exactly as before. No migration, no re-download.
  - Task 5.3 checks that no `~/Library/Application Support/io.github.camkeith.halo.dev` folder appears.
  - The app's user defaults domain moves to `io.github.camkeith.halo.dev` in Debug. Today the Release domain on this Mac holds only the window autosave key `NSWindow Frame HaloMainWindow`, so the Debug main window's placement resets once. Later settings will be per configuration, which is the intent.
  - add-model-store's scenario "Stored preference with the same name" named the `io.github.camkeith.halo` domain for a Debug build. After D5 a Debug build reads `io.github.camkeith.halo.dev`, so this change carries a MODIFIED delta (`specs/model-store/spec.md`) that names the app's own defaults domain.
- **Core ML (e5) cache: one recompile per OS build, then separate caches.** Debug `HaloSpeech` now fills `~/Library/Caches/io.github.camkeith.halo.dev.speech/com.apple.e5rt.e5bundlecache/`. Its first Ultra load after this change is a compile: 9.9 s on this Mac under the old id, and 11 to 59 s in research. The service already treats that correctly: it routes to Apple `SpeechTranscriber` while Ultra is `.loading` and logs `compile` for loads over 1,000 ms (add-speech-service D3, K1). Later launches hit the cache (about 0.4 to 0.9 s). This is the separation the topology report asked for: development never evicts a Release cache.
- **The 53 MB `~/Library/Caches/io.github.camkeith.halo.speech/` folder** that earlier Debug builds created is the Release service's cache name. It is left in place: deleting user cache folders is not this change's job, `aned` garbage-collects the ANE side, and a Release run on the same OS build would reuse it. The README explains how to delete it.
- **The `aned` system cache** cannot be cleared from user space anyway (gap-runtime-process-topology section 5.1).

### D7. Library validation: keep the Debug-only exception on the app, none on the services

- **Measured (D1 probe (b), task 5.4 repeats it on Halo):** with a self-signed identity, `TeamIdentifier=not set`, and dyld refuses a non-system library whose Team ID does not match. Two unset Team IDs do not match. That includes Xcode's `<App>.debug.dylib`, which holds all of a Debug app's code (`ENABLE_DEBUG_DYLIB`, on by default for Debug app targets), and the XCTest frameworks Xcode copies into the test host.
- **Decision:** `App/Halo-Debug.entitlements` keeps `com.apple.security.cs.disable-library-validation` exactly as the scaffold added it (D10 there). It stays Debug-only. Lint guard 4 keeps it out of `App/Halo.entitlements`, and Release never carries it.
- **The services get no entitlements file.** `otool -L` shows that both link only `/usr/lib` and `/System/Library` libraries (FluidAudio and MLX are static; smoke check 11 forbids embedded frameworks). Core ML models and MLX's `default.metallib` are not loaded by dyld, and Core ML and Metal compile out of process (gap-runtime-process-topology section 4 "Nothing needed ... library-validation exceptions"). Task 5.3 proves this by the pings and the Ultra load.
  - If a service ever fails with "different Team IDs" in task 5.3, the fix is a Debug-only `CODE_SIGN_ENTITLEMENTS: App/Halo-Debug.entitlements` on that service target. The task records that and stops for review, because lint guard 4 covers only the app's Release file.

### D8. Smoke check: configuration argument, check 2 per configuration, new check 13

- **Usage becomes `Scripts/smoke-check.sh <path to Halo.app> <Debug|Release>`**, and the Makefile runs `Scripts/smoke-check.sh $(APP) $(CONFIG)`. A missing or other second argument prints the usage and exits 2.
- **Check 2** expects `io.github.camkeith.halo` in Release and `io.github.camkeith.halo.dev` in Debug, plus `.speech` and `.llm` for the services.
- **Check 13, `signing-identity`.** For each of the app and both services:
  - The signer is `adhoc` when `codesign -dv` prints `Signature=adhoc`. Otherwise it is the leaf hash from `codesign -d -r-` (`certificate leaf = H"<40 hex>"`, lowercased), or `unknown` when neither applies.
  - **It fails if:** any signer is `unknown`; the three signers differ; the configuration is Release and the signer is not `adhoc`; or a non-adhoc bundle's designated requirement is not exactly `identifier "<its CFBundleIdentifier>" and certificate leaf = H"<leaf>"`.
  - **Not checked:** the check does not compare against the local keychain, so it behaves the same on CI and on a Mac without the identity. Whether the dev Mac's build actually used the identity is checked by the Makefile's `signing:` line and by tasks 5.1 and 5.2.
  - **The Release rule is interim.** `add-release-pipeline` replaces check 13's "Release is ad hoc" rule with a Developer ID check.

### D9. CI and Macs without the identity

- **Nothing changes in `.github/workflows/`.** GitHub-hosted runners have no `~/Library/Developer/HaloDevSigning/halo-dev.keychain-db`, so `identity Debug` prints nothing and the build is ad hoc as before. Check 13 accepts "all ad hoc", and check 2 expects the `.dev` ids.
- **No workflow runs `make dev-signing`.** Task 7.2 greps for it. Self-hosted runners (`add-gpu-test-workflow`) follow the same rule unless that change decides otherwise.

### D10. Threat model

- **Same-user code can sign as Halo Dev.** Any process running as the same user can read the password file (or the `-p` argument while `security` runs), unlock the keychain and sign arbitrary code with the "Halo Local Development" key. If that code is given the bundle id `io.github.camkeith.halo.dev`, TCC treats it as Halo Dev and lets it use every grant Halo Dev holds (Microphone, Accessibility, Input Monitoring once onboarding exists).
  - **Accepted for a development identity:** such a process already runs as the user, and on the dev Mac Halo Dev's grants are developer grants.
  - **Never used for Release:** the script returns no identity for Release, smoke check 13 fails a Release build that is not ad hoc, and Release gets Developer ID in `add-release-pipeline`.
  - **Do not grant Halo Dev Full Disk Access or other broad privileges.**
- **The certificate is not trusted system-wide and adds no trust settings.** It cannot sign anything that Gatekeeper or other users would accept. Only TCC rows that already name its leaf hash honor it.
- **The keychain stays unlocked until logout.** That exposes only this one key, under the same same-user threat as above.
- **The password and private key never enter the repository**, `build/`, the logs or the make output (D2, D3). Tasks 4.3 and 6.5 grep the repository, `build/` and design.md for the password file's contents.

### D11. How TCC persistence is verified without a prompt

This change triggers no TCC prompt, and an unattended agent cannot click one. Persistence is verified the way TCC decides it: by evaluating the stored code requirement against the new build.

- Task 5.2 saves build 1's designated requirement and makes a real code change (the `Halo.debug.dylib` SHA-256 must differ), then rebuilds.
- It then checks that `codesign -d -r-` is identical for the app and both services and that only the cdhash differs.
- It also runs `codesign --verify -R="<build 1 requirement>"` on build 2 and expects exit 0. The requirement text is passed as is, with no leading `=`: measured on this Mac on 2026-12-02, `-R="=<req>"` is a syntax error (`line 1:1: unexpected token: =`, exit 1), while an unsatisfied requirement exits 3 with `failed to satisfy specified code requirement`.
- The negative control: an ad hoc build (identity folder overridden to a missing path) fails the same `-R` check with exactly exit 3 and that message, which is what drops grants today. Exit 1 (a syntax or empty requirement) does not count, and the task checks that the saved requirement is non-empty and names `certificate leaf = H` before using it.
- The first real grant persisting across a rebuild is checked as the first task of `add-permissions-onboarding` (open question 3, K11).

## Dependency pins

- **No new package or tool dependency.** `Package.resolved` and the package manifests are unchanged.
- **The tools used are part of macOS and Xcode** on the pinned toolchain, with these versions verified on this Mac on 2026-12-02:
  - `/usr/bin/openssl`: LibreSSL 3.3.6 (macOS 26.1; ISC and OpenSSL-style licenses, shipped with macOS).
  - `/usr/bin/security` and `/usr/bin/codesign`: macOS 26.1 (25B78).
  - Xcode 26.0.1 (`.xcode-version`).
  - XcodeGen 2.49.0 (`Scripts/install-xcodegen.sh`, MIT, unchanged).
- **No upstream release to re-check**, since nothing is downloaded. Task 1.2 records the versions again before implementation.

## Risks / Trade-offs

| # | Risk | Mitigation |
|---|---|---|
| K1 | A build started from the Xcode GUI, or a direct `xcodebuild` call, signs ad hoc. The next `make build` then re-signs with the identity, but a GUI-built app run in between does not match the TCC requirement, so grants seem lost for that run | Rule in CLAUDE.md section 5 (build and run through `make`); README note; the Makefile prints `signing: <sha1>` or `signing: ad hoc` on every build |
| K2 | Rewriting the user keychain search list wrongly could drop the login keychain from it | Parse the list into an array; refuse to write an empty list; re-read and check that every prior entry is kept in order (D3 steps 1 and 4); print before and after; tasks 2.2 and 4.1 compare against the saved baseline |
| K3 | A future Xcode (27.2 in `upgrade-toolchain-xcode-27`) or macOS could refuse untrusted identities for signing or launch | That change re-runs task 5.1 and 5.3 checks; fallback is the Apple Development certificate (open question 2) or an ad hoc Debug build with grants reset by hand |
| K4 | The certificate expires after 3650 days (2036) | The DR names only the leaf hash; at expiry `make dev-signing-remove && make dev-signing` creates a new leaf and Debug TCC grants are reset once; recorded in README |
| K5 | The first Debug launch after this change recompiles Ultra under the new `HaloSpeech` id (about 10 to 59 s); until then dictation would use the Apple fallback | Expected and handled by the service (D6); task 5.3 records the time; happens once per OS build |
| K6 | A same-user process can sign as Halo Dev (D10) | Accepted for development only; never used for Release; no broad grants to Halo Dev |
| K7 | The keychain password appears as a `-p` argument in `ps` while `security` runs | Same principal as the file reader (D10); calls are short-lived; never logged |
| K8 | A locked keychain (after reboot) could make `codesign` show a GUI prompt during an unattended build | `identity` unlocks before every Debug build; a failed unlock fails the build with a fix message (D3) |
| K9 | Removing and recreating the identity changes the leaf hash, so existing Debug TCC grants stop matching | `install` reuses an existing identity and never regenerates it; `remove` prints the consequence; README documents it |
| K10 | A stale `~/Library/Caches/io.github.camkeith.halo.speech` folder (53 MB) stays behind | Harmless and reusable by a Release build (D6); README says how to delete it |
| K11 | macOS 26.1 `tccd` itself declines to record, or later to match, a grant for code whose leaf certificate is not anchored to a trusted root. D11 proves persistence only by requirement evaluation with `codesign`; this is unlikely (`codesign -v` passes and TCC evaluates the stored `csreq`) but unverified | The first task of `add-permissions-onboarding` grants one permission to the signed Debug build, rebuilds after a source change, and checks that the grant still applies. If it does not, Debug moves to an Apple Development certificate (open question 2), an owner action |

## Open questions

1. Should Debug show a distinct name (for example `INFOPLIST_KEY_CFBundleDisplayName = "Halo Dev"`) so System Settings privacy rows tell Debug and Release apart once both exist? Not in the synthesis row; owned by `add-permissions-onboarding`, which designs those rows.
2. When the owner enrolls in the Apple Developer Program (`add-release-pipeline`), should Debug move to an Apple Development certificate? That gives a Team ID, which would let the library-validation exception go, but it changes the leaf hash once and resets Debug grants once. Default: keep the self-signed identity.
3. Grant persistence end to end (a real Microphone or Accessibility grant surviving a rebuild) is checked as the first task of `add-permissions-onboarding`, with the fallback in K11. This change proves it by requirement evaluation (D11).

## Review decisions

Plan review findings (2026-12-02) were all verified and applied:
- Spec deltas: "Signing posture" and "Make is the command interface" (build-system), "Two embedded services" (xpc-services) and "Debug install trigger" (model-store) became MODIFIED deltas, so archived specs do not contradict each other. The ADDED "Shared logging identity and model store" requirement was dropped: the model-store "Store root" requirement and the app-shell logging requirement already own those rules; task 5.3 still checks them. "Debug app reaches its services" moved under the xpc-services MODIFIED requirement.
- The `codesign -R` form (D11, task 5.2) and the probe identifier (task 2.2 (d) and (e)) were measured on this Mac and corrected.
- The make-level fail-closed and locked-keychain checks were added as task 5.8 rather than a new 5.2, so the existing task numbers that design.md and tasks.md cite stay valid. Its locked-keychain step checks the outcome (exit 0, `signing: <SHA-1>` and the leaf in the app's requirement) instead of `security show-keychain-info`, whose behavior on a locked keychain was not measured.
- The read-back check got a testable seam (`check-list`, D3 step 4), option (a) of the finding.

No finding was rejected.

## Records

Tasks add one dated line here each when they record a measurement.

- 2026-12-02, task 1.2: `/usr/bin/openssl version` prints `LibreSSL 3.3.6`; `xcodebuild -version` prints `Xcode 26.0.1`; `sw_vers -buildVersion` prints `25B78`. The user keychain search list holds one entry, `~/Library/Keychains/login.keychain-db`, which is also the default keychain; `~/Library/Developer/HaloDevSigning` does not exist. The login keychain holds 14 certificates and one code-signing identity, an expired Apple Development certificate (`CSSMERR_TP_CERT_EXPIRED`, 0 valid identities), which this change leaves alone. Task 1.1 baseline: `make bootstrap && make build && make smoke` exits 0 with checks 1 to 12 `ok`.
- 2026-12-02, task 4.1: `make dev-signing` installed the real identity on this Mac and it is left installed. Identity SHA-1 `3293AC94B9D1A31F10F0257B73BADD07DB18E19B` ("Halo Local Development", public, not a secret) in `~/Library/Developer/HaloDevSigning/halo-dev.keychain-db` (folder mode 700, `keychain-password` mode 600). User keychain search list before: `~/Library/Keychains/login.keychain-db`; after: `~/Library/Keychains/login.keychain-db`, then `~/Library/Developer/HaloDevSigning/halo-dev.keychain-db`. Default keychain, login code-signing identities and the login certificate count (14) are unchanged. Task 4.2: a second `make dev-signing` exits 0 with the same SHA-1 and the keychain listed once. Task 4.3: the password appears in no tracked file and nowhere under `build/`.
- 2026-12-02, task 5.1: the first signed `make build` failed with `Signing for "HaloUI_HaloUI" requires a development team` (also `swift-crypto_Crypto`, `mlx-swift_Cmlx`); the recipe now passes `CODE_SIGN_STYLE=Manual` with the identity (D4). The signed build then gave the app, both services and `Halo.debug.dylib` the leaf `3293ac94b9d1a31f10f0257b73badd07db18e19b`, `flags=0x10000(runtime)`, `TeamIdentifier=not set`; `codesign --verify --strict --deep` and smoke check 13 pass.
- 2026-12-02, task 5.2: DR `identifier "io.github.camkeith.halo.dev" and certificate leaf = H"3293ac94b9d1a31f10f0257b73badd07db18e19b"` (services likewise with `.speech` and `.llm`) is identical before and after a source change; cdhash build 1 `c621783575fe910be935962e1f50b346fae190fe`, build 2 `3f01a01af83ce36bb6da69516c69ffc8608f3c64`; the `Halo.debug.dylib` SHA-256 differs; `codesign --verify -R=` with the build 1 DR exits 0 on build 2. Negative control (ad hoc build) exits 3 with `failed to satisfy specified code requirement`. The first negative control left a stale signed `HaloSpeech.xpc` in the app (smoke check 13 failed); fixed by the signer stamp in D4, then the negative control passed smoke.
- 2026-12-02, task 5.3: the signed Debug app launched; `ping ok service=speech` and `ping ok service=llm` once each, no `ping failed`, no `different Team IDs` from any Halo process (the task's unfiltered `log show` predicate also matches the `log` tool's own invocation line, so the count was taken with `AND process != "log"`). The store verified `parakeet-ultra-coreml ready` from `~/Library/Application Support/io.github.camkeith.halo/Models/`; no `io.github.camkeith.halo.dev` Application Support folder appeared; the new `~/Library/Caches/io.github.camkeith.halo.dev.speech/com.apple.e5rt.e5bundlecache` exists. Ultra load: first launch 9,756 ms (`compile`, parakeetV2 13,211 ms), second launch 440 ms. `-HaloTranscribeFile` on a `say` clip returned "quick brown fox" with `endOfSpeechToText ms=101.9 engine=ultra`. The services need no entitlements (D7).
- 2026-12-02, task 5.4: with the relative `CODE_SIGN_ENTITLEMENTS=App/Halo.entitlements` the build failed (`The file ".../Packages/HaloUI/App/Halo.entitlements" could not be opened`, also `swift-crypto_Crypto` and `mlx-swift_Cmlx`), so the task now passes the absolute path. Signed with the identity and without `disable-library-validation` (count `0`), Halo did not launch: `dyld: Library not loaded: @rpath/Halo.debug.dylib ... not valid for use in process: mapping process and mapped file (non-platform) have different Team IDs`. The D7 Debug-only exception stays; after `make build` the entitlement is back (count `1`) and `make smoke` passes checks 1 to 13.
- 2026-12-02, tasks 5.5 to 5.8: `make test` signed with `3293AC94B9D1A31F10F0257B73BADD07DB18E19B` passed (result `Passed`, 0 failed tests, `ServicePingTests` present) and `HaloAppTests.xctest` carries the leaf. A copy with `HaloLLM.xpc` re-signed ad hoc gives `FAIL 13 signing-identity: HaloLLM.xpc signer adhoc differs from Halo.app 3293ac94...` (and `FAIL 5`, since the outer seal no longer matches) with exit 1. `make build CONFIG=Release` printed `signing: ad hoc`; the app and both services are `Signature=adhoc`, without `disable-library-validation`, and Release smoke passes checks 2 and 13. A folder holding a keychain file but no password file stops `make build` and `make test` with exit 2 and `run make dev-signing to repair it` before any xcodebuild line. After `security lock-keychain`, `make build` exited 0 with no prompt, re-signed the app with the identity, and left the keychain unlocked (`no-timeout`).
