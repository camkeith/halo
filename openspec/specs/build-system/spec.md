# build-system Specification

## Purpose

Defines the reproducible way Halo is generated, built, signed, tested, linted and checked, on the dev machine and in CI, including the toolchain and dependency pins and the module boundaries every later change must keep.

## Requirements

### Requirement: Make is the command interface
Every developer and CI action SHALL be a `make` target: `bootstrap`, `generate`, `resolve`, `build`, `test`, `test-core`, `lint`, `format`, `design`, `docs-check`, `smoke`, `run`, `clean`, `dev-signing` and `dev-signing-remove`. CI SHALL invoke `make` targets rather than raw build commands, so a flag changes in one place.

#### Scenario: Every target exists
- **WHEN** `make -n <target>` is run for each target listed above
- **THEN** each exits zero

#### Scenario: CI uses make
- **WHEN** the CI workflow files are read
- **THEN** every build, test, lint and check step runs a `make` target

### Requirement: Pinned Xcode toolchain
The required Xcode version SHALL be recorded in `.xcode-version`. `make bootstrap` SHALL fail with an explanatory message when the selected Xcode differs, unless the caller overrides the expected version explicitly, and SHALL install the Metal toolchain component when it is missing.

#### Scenario: Wrong Xcode selected
- **WHEN** the selected Xcode's version differs from the one in `.xcode-version`
- **THEN** `make bootstrap` exits non-zero and prints both versions

#### Scenario: Explicit override
- **WHEN** `make bootstrap XCODE_VERSION=<version>` runs with that Xcode version selected
- **THEN** the version check passes

### Requirement: Generated Xcode project
The Xcode project SHALL be generated from `project.yml` by XcodeGen at the pinned version. `make bootstrap` SHALL install XcodeGen only from a release archive whose SHA-256 matches the pinned checksum, verifying it on every run. The generated project SHALL NOT be committed, except its `Package.resolved`.

#### Scenario: Fresh clone
- **WHEN** a developer clones the repo and runs `make bootstrap`
- **THEN** `Halo.xcodeproj` is generated and `git status` shows no changes

#### Scenario: Tampered tool download
- **WHEN** the downloaded XcodeGen archive's SHA-256 differs from the pinned checksum
- **THEN** `make bootstrap` exits non-zero and does not install it

#### Scenario: Tampered cached archive
- **WHEN** the XcodeGen archive kept from an earlier successful install is modified and `make bootstrap` runs again
- **THEN** `make bootstrap` exits non-zero and leaves no XcodeGen binary installed

### Requirement: Exact dependency pins
Every third-party Swift package that a Halo manifest declares SHALL be pinned to an exact version, and the full resolved graph (including transitive packages) SHALL be committed in `Package.resolved`. Builds and tests SHALL resolve only from that file and SHALL fail rather than pick a different version.

#### Scenario: Resolved file out of date
- **WHEN** a manifest requirement no longer matches the committed `Package.resolved`
- **THEN** `make build` fails instead of resolving a new version, and `make resolve` is the documented way to update the file

### Requirement: Builds go through xcodebuild
The app, its services and every test that links MLX SHALL be built with `xcodebuild`, never with `swift build`, so MLX's Metal shaders are compiled into the product.

#### Scenario: Build the app
- **WHEN** `make build` runs on a machine with the pinned Xcode and the Metal toolchain
- **THEN** it produces `Halo.app` with both services embedded and MLX's Metal library inside `HaloLLM.xpc`

### Requirement: Warnings are errors
Compiler warnings in Halo's own app, service and test targets and in its local packages SHALL be treated as errors, so a warning fails the build that compiles it.

#### Scenario: A warning fails the build
- **WHEN** a Halo source file introduces a compiler warning
- **THEN** the `make build`, `make test`, `make test-core` or `swift build` run that compiles it exits non-zero and names the file

### Requirement: Module boundaries
`HaloCore` SHALL depend on no package and import no UI, ML, media or system-integration framework (AppKit, Cocoa, SwiftUI, UIKit, Core ML, MLX, FluidAudio, AVFoundation, Core Audio, Audio Toolbox, Speech, Metal, Carbon). Only `HaloML` SHALL depend on ML packages. `make lint` SHALL fail when either rule is broken.

#### Scenario: Forbidden import in HaloCore
- **WHEN** a file under `Packages/HaloCore/Sources` adds `import AppKit`, `import Cocoa` or `import class AppKit.NSColor`
- **THEN** `make lint` exits non-zero and names the file

#### Scenario: Package dependency in HaloCore
- **WHEN** `Packages/HaloCore/Package.swift` declares a package dependency
- **THEN** `make lint` exits non-zero and names the manifest

#### Scenario: ML package outside HaloML
- **WHEN** a package manifest other than `Packages/HaloML/Package.swift` names `mlx-swift` or `FluidAudio`, `project.yml` declares a remote package, or a Swift file outside `Packages/HaloML` imports `MLX` (or an `MLX*` module) or `FluidAudio`
- **THEN** `make lint` exits non-zero and names the file

### Requirement: Fast core test loop
`make test-core` SHALL run the `HaloCore` tests with `swift test`, without generating the Xcode project and without models, GPU or network access.

#### Scenario: Core tests on a clean checkout
- **WHEN** `make test-core` runs on a clean checkout with no generated project and no network
- **THEN** the `HaloCore` tests build and pass

### Requirement: Full test suite without models or GPU
`make test` SHALL build with `xcodebuild` and run every unit and integration test in the scheme, including the embedded-service ping test, without downloading models or requiring a usable GPU, and SHALL write a result bundle under `build/`.

#### Scenario: Run the suite
- **WHEN** `make test` runs on a hosted CI runner or the dev machine
- **THEN** all tests pass and `build/Test.xcresult` exists

### Requirement: Signing posture
The app and both services SHALL be signed with the Hardened Runtime enabled and the App Sandbox off. Debug builds SHALL be signed with the local development identity when one is installed (capability `dev-signing`) and ad hoc otherwise. Release builds SHALL be signed ad hoc until `add-release-pipeline` introduces Developer ID signing. Release entitlements SHALL NOT disable library validation. Nested code SHALL be signed by Xcode, never with `codesign --deep`.

#### Scenario: Runtime flag on all three bundles
- **WHEN** `codesign -d --verbose=2` is run on `Halo.app`, `HaloSpeech.xpc` and `HaloLLM.xpc` after `make build`
- **THEN** each reports the `runtime` flag and `codesign --verify --strict --deep Halo.app` succeeds

#### Scenario: Release entitlements stay strict
- **WHEN** the Release entitlements file contains `com.apple.security.cs.disable-library-validation`
- **THEN** `make lint` exits non-zero and names that file

#### Scenario: Debug signer follows the installed identity
- **WHEN** `make build` runs for Debug on a Mac with the development identity, and again on a Mac without it
- **THEN** the first build's bundles carry `certificate leaf = H"<sha1>"` in their designated requirements and the second build's bundles report `Signature=adhoc`

### Requirement: Build smoke check
`make smoke` SHALL verify the built product's structure and fail on any mismatch: embedded services, bundle identifiers and versions, minimum macOS 26.0, arm64-only executables, signature and runtime flag, ML runtime confinement, no unexpectedly embedded frameworks, bundled fonts and licenses, the compiled app icon and the menu bar images.

#### Scenario: Smoke check passes on a correct build
- **WHEN** `make smoke` runs after `make build`
- **THEN** it exits zero and prints one passing line per check

#### Scenario: Smoke check catches a missing service
- **WHEN** `HaloLLM.xpc` is absent from the built app
- **THEN** `make smoke` exits non-zero and names the missing service

#### Scenario: Smoke check catches an embedded framework
- **WHEN** a framework bundle is present inside `HaloSpeech.xpc` or `HaloLLM.xpc`
- **THEN** `make smoke` exits non-zero and names that framework

### Requirement: Lint and format
Swift sources SHALL be formatted and linted with the Xcode toolchain's swift-format using the committed `.swift-format` configuration. `make lint` SHALL fail on any violation, on token drift and on brand color violations; `make format` SHALL rewrite sources in place.

#### Scenario: Unformatted source
- **WHEN** a Swift file violates the configured format
- **THEN** `make lint` exits non-zero naming the file, and after `make format` it passes

### Requirement: Documentation guard
`make docs-check` SHALL fail when `README.md` or `CLAUDE.md` is missing, when `README.md`, `CLAUDE.md` or a `Packages/*/CLAUDE.md` mentions a `make` target that does not exist, when `CLAUDE.md` omits a package under `Packages/` or a package lacks its own `CLAUDE.md`, or when `README.md` omits the Xcode version in `.xcode-version`.

#### Scenario: Stale make target in docs
- **WHEN** `README.md` mentions `make test-unit` and the Makefile has no such target
- **THEN** `make docs-check` exits non-zero and names `test-unit`

#### Scenario: Root docs missing
- **WHEN** neither `README.md` nor `CLAUDE.md` exists
- **THEN** `make docs-check` prints a failure for each and exits non-zero

### Requirement: Continuous integration
On every pull request and every push to `main` or `develop`, GitHub Actions SHALL run docs-check, lint, test-core, build, smoke and test on a GitHub-hosted macOS runner with the pinned Xcode and a read-only token. No workflow triggered by `pull_request` or `pull_request_target` SHALL run on a self-hosted runner.

#### Scenario: Pull request
- **WHEN** a pull request is opened against `develop`
- **THEN** the required CI job runs those six targets on a GitHub-hosted runner and the pull request is marked failing if any of them fails

#### Scenario: Pull request workflows stay on hosted runners
- **WHEN** any workflow file under `.github/workflows/` is triggered by `pull_request` or `pull_request_target`
- **THEN** none of its jobs runs on a self-hosted runner

### Requirement: Hub client confinement guard
`make lint` SHALL fail when a package manifest other than `Packages/HaloModels/Package.swift` names `swift-huggingface`, when a Swift file outside `Packages/HaloModels` imports a `HuggingFace` module, or when a Swift file under `Services/` imports `HaloModels`. Each failure SHALL name the file and line.

#### Scenario: Hub import in a service
- **WHEN** a Swift file under `Services/HaloLLM/` contains `import HuggingFace`
- **THEN** `make lint` exits non-zero and prints `FAIL hubConfinement` with that file

#### Scenario: Access-level import
- **WHEN** a Swift file under `Services/` contains `internal import HaloModels`, or a Swift file outside `Packages/HaloModels` contains `public import HuggingFace`
- **THEN** `make lint` exits non-zero and prints `FAIL hubConfinement` with that file

#### Scenario: Clean tree
- **WHEN** only `Packages/HaloModels` names and imports the Hub client
- **THEN** the guard prints `ok hubConfinement`

### Requirement: Network tests are opt-in
`make test` and CI SHALL run without network access to Hugging Face and SHALL never download a model. Tests that contact Hugging Face SHALL run only when `HALO_NETWORK_TESTS=1` is set, SHALL download at most a few megabytes, never a weight file, and SHALL write only to a temporary directory they remove.

#### Scenario: Default test run
- **WHEN** `make test` runs without `HALO_NETWORK_TESTS`
- **THEN** the network suites are reported as skipped and no request reaches `huggingface.co`

#### Scenario: CI configuration
- **WHEN** the workflow files under `.github/workflows/` are read
- **THEN** none sets `HALO_NETWORK_TESTS`

### Requirement: Real-model tests are opt-in
`make test` and CI SHALL run without loading any downloaded model. Tests that load real models SHALL run only when `HALO_MODEL_TESTS=1` reaches the test process (through `xcodebuild` as `TEST_RUNNER_HALO_MODEL_TESTS=1`), SHALL read models only from the already-installed store without writing to it or downloading anything, and SHALL create any audio they need at run time in a temporary directory they remove. No audio file SHALL be committed.

#### Scenario: Default test run
- **WHEN** `make test` runs without `TEST_RUNNER_HALO_MODEL_TESTS`, including on a Mac where Parakeet Ultra is installed
- **THEN** the real-model suite is reported as skipped and no Core ML model from the store is opened, neither by the tests nor by the speech service that the test host launches

#### Scenario: Opt-in run
- **WHEN** `TEST_RUNNER_HALO_MODEL_TESTS=1 make test` runs on a Mac with Parakeet Ultra installed
- **THEN** the real-model suite runs, synthesizes speech with `/usr/bin/say` into a temporary directory, and passes

#### Scenario: CI configuration
- **WHEN** the workflow files under `.github/workflows/` are read
- **THEN** none sets `HALO_MODEL_TESTS` or `TEST_RUNNER_HALO_MODEL_TESTS`

### Requirement: Speech engine tests run through Xcode
The `HaloML` package's speech engine tests SHALL be part of the `Halo` scheme's test action, so `make test` runs them, and SHALL never be run with `swift test`.

#### Scenario: Suite membership
- **WHEN** `make test` finishes
- **THEN** its result bundle lists the `HaloSpeechEngineTests` suites

### Requirement: Extra build settings for measurement builds
The Makefile SHALL accept an optional `BUILD_SETTINGS` variable, empty by default, whose value is passed to every `xcodebuild` build and test call as build settings, so a developer can make an optimized build of the Debug configuration for latency measurement without calling `xcodebuild` directly. CI SHALL NOT set it.

#### Scenario: Default build unchanged
- **WHEN** `make build` runs without `BUILD_SETTINGS`
- **THEN** the `xcodebuild` command line is the same as before this change

#### Scenario: Optimized measurement build
- **WHEN** `make build BUILD_SETTINGS='SWIFT_OPTIMIZATION_LEVEL=-O'` runs
- **THEN** the Debug app is built with Swift optimization for every target, including the FluidAudio package, and still contains its Debug-only launch arguments

### Requirement: Separate Debug bundle identifiers
Debug builds SHALL use the bundle ids `io.github.camkeith.halo.dev` (app), `io.github.camkeith.halo.dev.speech`, `io.github.camkeith.halo.dev.llm` and `io.github.camkeith.halo.dev.tests`, whether or not a development identity is installed. Release builds SHALL keep `io.github.camkeith.halo`, `io.github.camkeith.halo.speech` and `io.github.camkeith.halo.llm`, which are permanent.

#### Scenario: Debug product ids
- **WHEN** `make build` finishes
- **THEN** the `CFBundleIdentifier` values of `Halo.app`, `HaloSpeech.xpc` and `HaloLLM.xpc` are `io.github.camkeith.halo.dev`, `io.github.camkeith.halo.dev.speech` and `io.github.camkeith.halo.dev.llm`

### Requirement: Debug-only library-validation exception
The Debug app SHALL keep the entitlement `com.apple.security.cs.disable-library-validation`. Debug builds signed with the self-signed development identity have no Team ID, and without that entitlement dyld rejects `Halo.debug.dylib` and the frameworks copied into the test host. The services SHALL have no entitlements file as long as they load no non-system library.

#### Scenario: Signed Debug app runs and hosts tests
- **WHEN** the Debug app signed with the development identity is launched and `make test` runs
- **THEN** the app loads `Halo.debug.dylib`, both services answer their pings, and the hosted `HaloAppTests` pass

#### Scenario: Exception removed
- **WHEN** a Debug build with the development identity is signed with `App/Halo.entitlements` instead
- **THEN** launching its executable fails in dyld with "different Team IDs"

### Requirement: Smoke check verifies one signer
`make smoke` SHALL pass the build configuration to the smoke check. The check SHALL expect the bundle ids of that configuration, and SHALL fail unless the app and both services have the same signer: all ad hoc, or all signed with the same certificate leaf, each with the designated requirement `identifier "<its bundle id>" and certificate leaf = H"<sha1>"`. In Release, all three SHALL be ad hoc until `add-release-pipeline` introduces Developer ID signing.

#### Scenario: Mixed signers
- **WHEN** a copy of a Debug app signed with the development identity has `HaloLLM.xpc` re-signed ad hoc and the smoke check runs on the copy
- **THEN** it prints `FAIL 13 signing-identity` naming the differing bundle and exits non-zero

#### Scenario: Release smoke
- **WHEN** `make build CONFIG=Release` and `make smoke CONFIG=Release` run
- **THEN** check 2 accepts the Release ids and check 13 passes only because all three bundles are ad hoc

### Requirement: HaloPlatform package
`Packages/HaloPlatform` SHALL be a local Swift package (swift-tools 6.2, macOS 26.0, warnings as errors) with product `HaloPlatform` and test target `HaloPlatformTests`, depending only on `HaloCore`. The Halo scheme SHALL run `HaloPlatformTests`, and `swift test --package-path Packages/HaloPlatform` SHALL pass without a network or a permission prompt. It SHALL have its own `CLAUDE.md`.

#### Scenario: Package tests
- **WHEN** `swift test --package-path Packages/HaloPlatform` runs on a Mac with no grants for the test runner
- **THEN** it exits 0 and no permission alert appears

### Requirement: HaloPlatform confinement
Only the `Halo` app target SHALL link `HaloPlatform`; the services SHALL NOT, and `HaloAppTests` SHALL import it (and `HaloModels`) without linking it. Lint guard 8 (`platformConfinement`) SHALL fail on `import HaloPlatform` in any Swift file under `Services/` and on any `HaloPlatform` mention in a `Packages/*/Package.swift` other than its own.

#### Scenario: Services stay clean
- **WHEN** `make build` finishes
- **THEN** `HaloSpeech.xpc` and `HaloLLM.xpc` contain no `HaloPlatform` symbol and the app's code does

#### Scenario: A service imports HaloPlatform
- **WHEN** a Swift file under `Services/` contains `import HaloPlatform`
- **THEN** `make lint` prints a line starting `FAIL platformConfinement` and exits 1

### Requirement: Microphone entitlement and usage description
Both app entitlements files SHALL grant `com.apple.security.device.audio-input`, and the app's Info.plist SHALL contain `NSMicrophoneUsageDescription`. Smoke check 14 (`microphone`) SHALL fail when the built app's signed entitlements lack the key or its Info.plist lacks the description.

#### Scenario: Smoke check
- **WHEN** `make smoke` runs on a fresh `make build`
- **THEN** its output contains `ok 14 microphone`

#### Scenario: Missing usage description
- **WHEN** the smoke check runs on a copy of the app whose Info.plist lacks `NSMicrophoneUsageDescription`
- **THEN** its output contains `FAIL 14 microphone`

### Requirement: Generated onboarding and motion tokens
`Scripts/gen-design.py` SHALL emit `HaloTokens.Onboarding` (`windowWidth`, `windowHeight`, `plateWidth`) and `HaloTokens.Motion` (durations in seconds, live attack and release) from `Design/System/tokens.json`, and `make lint` SHALL fail when the generated file is out of date.

#### Scenario: Token change without regeneration
- **WHEN** `tokens.json` `onboarding.window` changes and `make design` is not run
- **THEN** `make lint` fails on the token check

### Requirement: Brand image copies stay identical
Lint guard 7 (`brandCopies`) SHALL fail when any SVG in `Packages/HaloUI/Sources/HaloUI/Resources/Brand/` differs byte for byte from the file of the same name in `Design/Brand/logo/`, or has no such source.

#### Scenario: Edited copy
- **WHEN** one byte of `Packages/HaloUI/Sources/HaloUI/Resources/Brand/halo-mark.svg` changes
- **THEN** `make lint` prints a line starting `FAIL brandCopies` and exits 1

### Requirement: Static SQLCipher in the app
SQLCipher SHALL be compiled from the pinned 4.20.0 sources and linked statically into `Halo.app`. The app and both XPC services SHALL NOT link `libsqlite3` or embed `SQLCipher.framework`. `sqlite3_open_v2` SHALL be a defined symbol in the app binary and SHALL NOT be a defined symbol in either service. No package manifest SHALL depend on `SQLCipher.swift`.

#### Scenario: App binary defines the SQLCipher symbols
- **WHEN** `make smoke` inspects a Debug or Release build
- **THEN** check 15 passes: the app binary defines `_sqlite3_open_v2` as a non-undefined symbol, and `otool -L` of the app and both services lists neither `libsqlite3` nor `SQLCipher.framework`

#### Scenario: No dynamic SQLCipher framework
- **WHEN** the built `Halo.app` bundle is searched for frameworks
- **THEN** no `SQLCipher.framework` is present

### Requirement: Store package confinement
`make lint` SHALL fail when a package manifest other than the `HaloData` manifest and its vendored GRDB fork names GRDB or SQLCipher, when a Swift file outside `Packages/HaloData` imports GRDB, when a Swift file under `Services/` imports `HaloData` or GRDB, or when a source file links the system SQLite library (`link "sqlite3"` or `-lsqlite3`). Each failure SHALL name the file and line. The store sources SHALL NOT call `usePassphrase`.

#### Scenario: Service imports the store
- **WHEN** a Swift file under `Services/` contains `import HaloData`
- **THEN** `make lint` exits non-zero and prints `FAIL storeConfinement` with that file

#### Scenario: System SQLite link
- **WHEN** a module map under `Packages/` contains `link "sqlite3"`
- **THEN** `make lint` exits non-zero and prints `FAIL storeConfinement` with that file

#### Scenario: Clean tree
- **WHEN** only `Halo.app` links `HaloData` and the vendored fork links the static SQLCipher target
- **THEN** the guard prints `ok storeConfinement`

### Requirement: Store tests stay offline
`make test` and CI SHALL exercise the store without network access and without the login keychain, the real Application Support root, or a permission prompt. Tests SHALL pass an explicit temporary root and an in-memory key store.

#### Scenario: Default test run
- **WHEN** `make test` runs
- **THEN** the store suites pass without opening a network connection and without creating `HaloData.noindex` under the user Application Support directory

### Requirement: Generated web tokens
`Scripts/gen-design.py` SHALL also write `website/src/styles/tokens.css` from `Design/System/tokens.json`: colors with light values in `:root`, dark values under `prefers-color-scheme: dark` and in a `.lydite` scope, High Contrast values under `prefers-contrast: more`, and the motion, spacing, radius, type, shadow and size values the site uses. `--check` SHALL report the file when it is out of date, so `make lint` fails.

#### Scenario: Token change
- **WHEN** a color value in `tokens.json` changes and `make design` has not run
- **THEN** `make lint` prints `out of date: website/src/styles/tokens.css (run make design)` and exits 1

#### Scenario: Regeneration is stable
- **WHEN** `make design` runs twice in a row
- **THEN** the second run writes nothing and `gen-design.py --check` exits 0

### Requirement: Astro website project
`website/` SHALL be an Astro project with static output, React islands and TypeScript in strict mode. Every page SHALL be prerendered HTML. `astro check` SHALL report no errors, warnings or hints. Astro telemetry SHALL be disabled by `ASTRO_TELEMETRY_DISABLED=1` in every make target and CI step, and the targets SHALL run the locally installed `astro` binary, never `npx`.

#### Scenario: Static output
- **WHEN** `make site-build` runs
- **THEN** `website/dist/` contains `index.html`, `privacy/index.html`, `terms/index.html` and `404.html`, and no server or adapter output

#### Scenario: No telemetry
- **WHEN** the Makefile and `.github/workflows/website.yml` are read
- **THEN** every step that runs `astro` sets `ASTRO_TELEMETRY_DISABLED=1`

### Requirement: Dependency policy
Every npm dependency SHALL be pinned to an exact version that was published at least 7 days before it was pinned, with `website/package-lock.json` committed and `website/.npmrc` setting `engine-strict=true`, `ignore-scripts=true` and `save-exact=true`. The Node version SHALL be pinned in `website/.nvmrc` and bounded in `package.json` `engines`. Each dependency's version, publish date and license SHALL be recorded in design.md, and no GPL or AGPL package SHALL appear in the lock.

#### Scenario: Exact pins
- **WHEN** `website/package.json` is read
- **THEN** every dependency version is an exact version with no `^`, `~`, range or tag, and each matches design.md D30

#### Scenario: Install scripts stay off
- **WHEN** `npm ci` runs in `website/`
- **THEN** no package install script runs and `astro build` still succeeds

### Requirement: Website make targets
`make site` SHALL run the Astro dev server bound to 127.0.0.1 on port 8787. `make site-build` SHALL run `npm ci` and `astro build` into `website/dist/` (gitignored). `make site-preview` SHALL serve the built site with `astro preview` on 127.0.0.1:8787 with the production Content Security Policy header. `make infra-check` SHALL run `terraform fmt -check`, `terraform init -backend=false` and `terraform validate` in `infra/website/` with the pinned Terraform.

#### Scenario: Local only
- **WHEN** `make site` or `make site-preview` is running
- **THEN** `http://127.0.0.1:8787/` returns the page and the server listens on no address other than 127.0.0.1

#### Scenario: Pinned Terraform
- **WHEN** `make infra-check` runs on the dev Mac without a `TERRAFORM` override
- **THEN** it installs Terraform 1.17.2 into `.tools/` after checking the archive's SHA-256, and fails if the checksum differs

### Requirement: One site URL
The site's absolute origin SHALL be set in one place, the Makefile's `SITE_URL` (default `http://127.0.0.1:8787/`), passed to `astro build` and `site-check.py`; `astro.config.mjs` SHALL fail when `SITE_URL` is missing. The repository SHALL contain no AWS account id, bucket name or distribution domain.

#### Scenario: Deploy origin
- **WHEN** `make site-deploy` builds the site
- **THEN** every canonical, `og:url` and `og:image` URL in `website/dist/` starts with `https://<distribution_domain>/` from `terraform output`

### Requirement: make site-check
`make site-check` SHALL run `gen-design.py --check`, `make site-build`, `astro check` and `Scripts/site-check.py` (Python standard library, 3.9 compatible, run with `/usr/bin/python3 -I`), running every step even after one fails and failing if any did. `site-check.py` SHALL print one `FAIL site-check:` line per problem and exit 1, or print `ok site-check`, applying the rules in the following requirements and design.md D36, and SHALL print the per-page byte totals and the JavaScript total.

#### Scenario: Clean site
- **WHEN** `make site-check` runs on the finished site
- **THEN** it prints `ok site-check` and exits 0

### Requirement: Site check for URLs and requests
`site-check.py` SHALL fail on an absolute `http(s)` URL other than the repository, the `SITE_URL` canonical and Open Graph URLs and SVG namespaces, in the built HTML, CSS and SVG and in the website sources, the legal Markdown, the infrastructure files and the workflow; on a resource reference in the built site that is not same-origin; and on a network, cookie or storage API in Halo's own website code.

#### Scenario: Third-party font
- **WHEN** `website/src/styles/site.css` gains `@import url(https://fonts.googleapis.com/css2?family=Archivo)`
- **THEN** `make site-check` prints a `FAIL site-check:` line for that URL and exits 1

### Requirement: Site check for accessibility and links
`site-check.py` SHALL fail on an `img` without `alt`, a visible `svg` without an accessible name, a focusable element inside an `aria-hidden` element, and a broken link, asset or fragment in the built site.

#### Scenario: Broken link
- **WHEN** a page links to `/missing/`
- **THEN** `make site-check` prints a `FAIL site-check:` line for that link and exits 1

#### Scenario: Off-site link without a new tab
- **WHEN** a built link to `https://github.com/camkeith/halo` lacks `target="_blank"`, or a link to `/privacy/` has a `target`
- **THEN** `make site-check` prints a `FAIL site-check:` line naming the file and the link and exits 1

### Requirement: Font and brand files ship intact
The font license files in `website/public/fonts/` and the brand SVGs in `website/public/brand/` SHALL be byte-identical to their sources in `Packages/HaloUI` and `Design/Brand`; the license files SHALL be exempt from the content rules only while they are identical.

#### Scenario: Font licenses ship intact
- **WHEN** `make site-check` runs on the finished site, whose `OFL-*.txt` files contain the license's own absolute URLs
- **THEN** it does not fail on those URLs, and it fails if either license file differs from its `HaloUI` source

### Requirement: Site check for content
`site-check.py` SHALL fail on an em dash; a literal color in the website sources outside `tokens.css`, a `style` attribute in the built HTML, or `theme-color` values that differ from `ground`; "open source" in any checked file (built from parts so the check never matches its own source) or a listed competitor name on the built features or 404 page; a stray availability string; a hallmark whose text disagrees with its `data-latency-ms`; or missing page metadata.

#### Scenario: Literal color
- **WHEN** `website/src/styles/site.css` gains `color: #ffffff`
- **THEN** `make site-check` prints a `FAIL site-check:` line naming that file and line, and exits 1

### Requirement: Site check for budgets
`site-check.py` SHALL fail on a page over its byte budget, on more than 110 KB of gzip-compressed JavaScript on the features page, on any JavaScript on the other pages, and on a source map in the built site.

#### Scenario: Script on a legal page
- **WHEN** the legal page layout gains a client script
- **THEN** `make site-check` reports JavaScript on `privacy/index.html` and `terms/index.html` and exits 1

#### Scenario: Over the JavaScript budget
- **WHEN** the features page's scripts exceed 110 KB gzip-compressed
- **THEN** `make site-check` reports the measured total and the budget and exits 1

### Requirement: Content Security Policy file
`infra/website/content-security-policy.txt` SHALL be the only source of the site's Content Security Policy, read by Terraform and by `astro preview`. It SHALL allow only `'self'` and the `sha256-` hashes of the inline scripts and styles the build emits, with `frame-ancestors 'none'`, and SHALL NOT contain `'unsafe-inline'`, `'unsafe-eval'`, a wildcard, a scheme source or a host.

#### Scenario: Unsafe keyword
- **WHEN** `'unsafe-inline'` is added to the file
- **THEN** `make site-check` reports it and exits 1

### Requirement: Site check for CSP hashes
`site-check.py` SHALL fail when an inline script or style in the built site has no hash in `content-security-policy.txt`, or when the file holds a hash that no built page uses.

#### Scenario: Astro runtime changes
- **WHEN** a dependency upgrade changes the inline island runtime Astro emits
- **THEN** `make site-check` names the inline script and its missing hash and exits 1 until the file is updated

### Requirement: Private S3 origin
`infra/website/` SHALL define, with Terraform and the `hashicorp/aws` provider pinned to exact versions in `us-east-1`, a private S3 bucket (all public access blocked, bucket owner enforced, SSE-S3, versioning on) whose policy lets only one CloudFront distribution read objects, through Origin Access Control. State SHALL be local and gitignored, `.terraform.lock.hcl` SHALL be committed, and the outputs SHALL be the bucket name, the distribution id and the distribution domain.

#### Scenario: Validate
- **WHEN** `make infra-check` runs
- **THEN** `terraform fmt -check`, `terraform init -backend=false` and `terraform validate` succeed with no credentials

#### Scenario: Bucket access
- **WHEN** the bucket policy is read
- **THEN** it allows only `s3:GetObject` to the CloudFront service principal on the condition that the source ARN is this distribution

### Requirement: CloudFront distribution
The distribution SHALL redirect HTTP to HTTPS, serve HTTP/2 and HTTP/3, use `PriceClass_100` and compression, use `index.html` as the default root object, map directory paths to `index.html` with a CloudFront Function, and answer 403 and 404 errors with `/404.html` and status 404.

#### Scenario: Distribution settings
- **WHEN** `infra/website/main.tf` is read
- **THEN** the distribution has `redirect-to-https`, `http2and3`, `PriceClass_100`, `compress = true`, `default_root_object = "index.html"`, the viewer-request function and both error responses

### Requirement: Security headers
A CloudFront response headers policy SHALL send HSTS, `X-Content-Type-Options: nosniff`, `Referrer-Policy: strict-origin-when-cross-origin`, a `Permissions-Policy` denying camera, microphone and geolocation, and the Content Security Policy from `content-security-policy.txt`.

#### Scenario: Headers policy
- **WHEN** the response headers policy in `infra/website/main.tf` is read
- **THEN** it sets each of those headers with override on, and its CSP comes from the file

### Requirement: No access logs
The website infrastructure SHALL configure no access logging of any kind: no S3 server access logs, no CloudFront standard or real-time logs, and no CloudFront Function log output.

#### Scenario: No logs
- **WHEN** `infra/website/*.tf` is searched for `logging_config`, `aws_s3_bucket_logging`, `realtime_log_config`, `aws_cloudwatch_log_delivery` and `target_bucket`, and `infra/website/*.tf` and `infra/website/functions/*.js` are searched for `console.log`
- **THEN** there is no match, and `make site-check` fails if one is added

### Requirement: Deploy guards
`make site-deploy` SHALL refuse to run when `git status --porcelain` prints anything or when a Terraform output is missing or empty, before building or contacting AWS.

#### Scenario: Dirty tree
- **WHEN** `make site-deploy` runs with an uncommitted change
- **THEN** it prints why it refused and exits 1 before building or contacting AWS

#### Scenario: Not applied
- **WHEN** `make site-deploy` runs before `terraform apply` has created the outputs
- **THEN** it names the missing output and exits 1 before building

### Requirement: Deploy uploads and caching
`make site-deploy` SHALL build with `SITE_URL` from the distribution domain, upload `/_astro/` with `Cache-Control: public,max-age=31536000,immutable`, upload every other file with `Cache-Control: no-cache` while deleting files no longer built, invalidate `/*`, and then prune stale hashed files.

#### Scenario: Upload order
- **WHEN** `make site-deploy` runs with stub `aws` and `terraform` commands that log their arguments
- **THEN** the log shows the `_astro/` upload, the main upload with deletion, the invalidation of `/*` and the prune, in that order

### Requirement: AWS writes by the lead only
Only the lead SHALL run `make site-deploy` and `terraform apply`; agents and CI SHALL NOT run `terraform apply`, `terraform plan` against real credentials or any AWS write.

#### Scenario: CI holds no credentials
- **WHEN** `.github/workflows/website.yml` is read
- **THEN** no step references a secret, AWS credentials or a deploy

### Requirement: Website CI triggers and permissions
`.github/workflows/website.yml` SHALL run on pull requests that change `website/**`, `infra/website/**`, `docs/legal/**`, `Design/System/tokens.json`, `Design/Brand/**` (the brand copies and the live mark geometry), `Scripts/gen-design.py`, `Scripts/site-check.py`, `Scripts/site-deploy.sh`, the `Makefile` or the workflow itself, on `ubuntu-latest` with only `contents: read` and a `timeout-minutes` limit, and SHALL NOT deploy.

#### Scenario: Unrelated pull request
- **WHEN** a pull request changes only `App/`
- **THEN** the website workflow does not run

### Requirement: Website CI steps
The website workflow SHALL pin every action by full commit SHA with the version in a comment, check out without persisted credentials, install Node from `website/.nvmrc`, run `make site-check`, install the pinned Terraform with a SHA-pinned action and run `make infra-check`.

#### Scenario: Least privilege
- **WHEN** the workflow file is read
- **THEN** its only permission is `contents: read`, every `uses:` line has a 40-character SHA and a version comment, and its `run` steps are `make site-check` and `make infra-check`

### Requirement: Documentation of the site
README.md SHALL have a Website section naming `make site`, `make site-check` and `make site-deploy` and saying the address is the CloudFront URL printed by `terraform output` until a domain exists. CLAUDE.md SHALL list `website/` and `infra/website/` in the layout, the website make targets, and a website rules paragraph with the AWS deploy rule and the no-logs promise. `make docs-check` SHALL pass.

#### Scenario: Docs guard
- **WHEN** `make docs-check` runs after the docs are updated
- **THEN** it prints `ok docs-check`

### Requirement: Design and synthesis records
DESIGN.md SHALL describe the self-hosted web fonts, and the synthesis section 10 SHALL have a row for `add-website` describing the Astro site and the AWS hosting.

#### Scenario: Synthesis row
- **WHEN** synthesis section 10 is read
- **THEN** it has a row 2b for `add-website` with the same five columns as its neighbors

### Requirement: HaloPlatform's one third-party dependency
`Packages/HaloPlatform/Package.swift` SHALL depend on `HaloCore` and on `https://github.com/sindresorhus/KeyboardShortcuts` pinned `exact: "3.1.0"`, and on nothing else. The committed `Package.resolved` SHALL pin KeyboardShortcuts at revision `772133d9dbe800fdac0473226822994c5c162c58`. `project.yml` SHALL still declare no remote package. This replaces the earlier rule that HaloPlatform depends only on HaloCore.

#### Scenario: Pin
- **WHEN** `grep -A5 '"keyboardshortcuts"' Halo.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved` runs
- **THEN** it shows version `3.1.0` and revision `772133d9dbe800fdac0473226822994c5c162c58`

#### Scenario: No remote package in the project
- **WHEN** `make lint` runs
- **THEN** guard 5 passes

### Requirement: KeyboardShortcuts stays inside HaloPlatform
Only Swift files under `Packages/HaloPlatform/Sources/HaloPlatform/` SHALL `import KeyboardShortcuts`, and no manifest other than `Packages/HaloPlatform/Package.swift`, nor `project.yml`, SHALL name it. `make lint` SHALL run guard 10 (`shortcutsConfinement`), which fails on any other import or manifest entry.

#### Scenario: Import in the app rejected
- **WHEN** a Swift file in `App` contains `import KeyboardShortcuts`
- **THEN** `make lint` fails naming guard 10 and the file

#### Scenario: Clean tree passes
- **WHEN** `make lint` runs on this change
- **THEN** it prints `ok shortcutsConfinement`

### Requirement: insbench target
`Packages/HaloPlatform` SHALL contain the executable target `insbench`, depending on `HaloPlatform` only, built with warnings as errors, runnable with `swift run --package-path Packages/HaloPlatform insbench <command>`, and SHALL NOT be linked by `Halo.app`.

#### Scenario: Build
- **WHEN** `swift build --package-path Packages/HaloPlatform --product insbench` runs
- **THEN** it exits 0 with no warning

#### Scenario: Not in the app
- **WHEN** `make build` finishes
- **THEN** the app bundle contains no `insbench` binary

### Requirement: Input safety guard
`make lint` SHALL run guard 9 (`inputSafety`), which fails when a Swift file under `App`, `Services` or `Packages/*/Sources` contains `.defaultTap`, `AXManualAccessibility`, `AXEnhancedUserInterface` or `tccutil`, or when a Swift file outside `Packages/HaloPlatform/Sources/insbench/` contains `.post(tap:` or `CGEventPost(`.

#### Scenario: Active tap rejected
- **WHEN** a Swift file in `App` contains `.defaultTap`
- **THEN** `make lint` fails naming guard 9 and the file

#### Scenario: Clean tree
- **WHEN** `make lint` runs on this change
- **THEN** it prints `ok inputSafety`

### Requirement: Listening menu bar image
`Halo.app` SHALL contain `halo-menubar-listening-18.png` and `halo-menubar-listening-18@2x.png`, and smoke check 10 SHALL fail unless they are byte-identical to the files in `Design/Brand/MenuBar/`.

#### Scenario: Smoke
- **WHEN** `make smoke` runs on a plain build
- **THEN** check 10 passes, and it fails when `halo-menubar-listening-18.png` is missing from the bundle

### Requirement: Settings window tokens
`Design/System/tokens.json` SHALL define `layout.settingsWindow` with `width` 600 and `height` 620, and `make design` SHALL emit them as `HaloTokens.Layout.settingsWindowWidth` and `settingsWindowHeight`. `onboarding.steps` SHALL list `anywhere` after `try`.

#### Scenario: Generated tokens
- **WHEN** `make design` runs
- **THEN** `Tokens.swift` defines both settings window constants and `gen-design.py --check` exits 0

### Requirement: Vendored CPU-only llama.cpp
The repository SHALL contain llama.cpp tag `b12887` (commit `e89795bf78b5642f851d208c18e80de01eabbc3a`) as a source drop in `Packages/HaloML/Vendor/LlamaCPU/` (a local package named `LlamaCPU` with one target `CLlama` and an explicit module map over one public C header directory), produced only by `Scripts/vendor-llama.sh`, which verifies the commit and contains no generated unity file and no absolute path into its temporary clone.

#### Scenario: Vendor script verifies the commit
- **WHEN** `Scripts/vendor-llama.sh` clones a tag whose commit is not `e89795bf78b5642f851d208c18e80de01eabbc3a`
- **THEN** it exits non-zero and changes nothing in the vendor tree

### Requirement: llama.cpp build properties
The build SHALL compile the vendored llama.cpp with optimization in every configuration, with the CPU weight-repacking path, no GPU backend and no dynamically loaded backend, and SHALL link it statically into `HaloSpeech.xpc` only. The build and CI SHALL NOT run CMake or download llama.cpp.

#### Scenario: Backend features
- **WHEN** the llama.cpp runtime test reads the system info
- **THEN** it reports `DOTPROD = 1`, `REPACK = 1` and `LLAMAFILE = 1` and exactly one backend device, of type CPU

#### Scenario: CI build
- **WHEN** CI runs `make build` on a clean checkout
- **THEN** llama.cpp is compiled from the committed sources with no network access and no CMake

### Requirement: llama.cpp smoke check
`make smoke` SHALL fail when any bundle Mach-O contains a ggml Metal symbol, when the app binary, its Debug dylib or `HaloLLM.xpc` defines `llama_process` or `ggml_init`, when any `.so`, `libggml*` or `libllama*` file is in the bundle, or, in a Debug build whose `HaloSpeech` image has the symbol, when `ggml_vec_dot_q4_K_q8_K` contains no `sdot` instruction.

#### Scenario: Smoke on a Debug build
- **WHEN** `make smoke` runs on a Debug build of this change
- **THEN** check 17 `llama-confinement` passes along with checks 1 to 16

#### Scenario: A loose backend bundle
- **WHEN** a `libggml-cpu.so` file is placed inside a copy of the built app and `make smoke` checks that copy
- **THEN** check 17 fails and names the file

### Requirement: llama.cpp lint guard
`make lint` SHALL fail when a manifest other than `Packages/HaloML/Package.swift` and the vendored manifest names the vendored package, or when a Swift file outside `HaloSpeechEngine` and its tests imports `CLlama`.

#### Scenario: Import outside the engine
- **WHEN** a Swift file in `Packages/HaloPlatform` imports `CLlama`
- **THEN** `make lint` fails guard 5

### Requirement: Dictation load gate targets
The Makefile SHALL provide `make g0`, which builds Debug with Swift optimization, synthesizes the fixtures, runs the Debug fixture feed in Halo and prints the gate report, failing when the gate fails; and `make g0-check`, which tests the report's percentiles and each gate clause on in-memory cases and committed sample data without building or launching the app. CI SHALL run `make g0-check`.

#### Scenario: Offline check
- **WHEN** `make g0-check` runs on a machine without a Halo build
- **THEN** it exits 0 after checking the nearest-rank percentile, that 199 pairs, a p95 of 501 ms, a background step p99 of 151 ms and a p50 ratio of 1.06 each fail, that a ratio of exactly 1.05 passes, and that the passing sample passes and the failing sample fails

### Requirement: Opt-in model and latency suites
The real-model cleanup harness SHALL run only when `TEST_RUNNER_HALO_MODEL_TESTS=1` is set, and its latency assertions only when `TEST_RUNNER_HALO_CLEANUP_LATENCY=1` is also set; CI SHALL set neither, and `make test` SHALL need no model, no network and no download.

#### Scenario: CI test run
- **WHEN** CI runs `make test`
- **THEN** the rule harness and the llama.cpp backend test run and the model harness is skipped

### Requirement: Language model engine pins
`Packages/HaloML/Package.swift` SHALL pin mlx-swift 0.31.4, mlx-swift-lm 3.31.4, swift-transformers 1.4.0 and swift-jinja 3.2.1 exactly, and only `HaloLLMEngine` SHALL depend on mlx-swift-lm, swift-transformers and swift-jinja. `HaloLLM.xpc` SHALL be the only bundle that links them and the only bundle containing MLX's Metal library.

#### Scenario: Pins in the manifest
- **WHEN** `Packages/HaloML/Package.swift` and `Package.resolved` are read
- **THEN** they show exactly those four versions

#### Scenario: Metal library placement
- **WHEN** `make smoke` runs on a built app
- **THEN** check 7 finds MLX's `default.metallib` only inside `HaloLLM.xpc`, and check 12 finds no `MLXLMCommon`, `Tokenizers` or `Jinja` symbols in the app or `HaloSpeech.xpc`

### Requirement: Engine imports stay in the engine
No manifest other than `Packages/HaloML/Package.swift` SHALL name swift-transformers or swift-jinja, and no Swift file outside `HaloLLMEngine` and its tests SHALL import `Tokenizers`, `Jinja`, `MLXLMCommon` or `MLXLLM`; `make lint` SHALL fail when one does.

#### Scenario: Tokenizer import in the speech engine
- **WHEN** a file under `Packages/HaloML/Sources/HaloSpeechEngine` imports `Tokenizers`
- **THEN** lint guard 5 reports it and `make lint` fails

### Requirement: Only the app reaches Hugging Face
No Swift file outside `Packages/HaloModels` SHALL import a `HuggingFace` module or swift-transformers' `Hub` module, and `make lint` SHALL fail when one does.

#### Scenario: Hub import in the engine
- **WHEN** a file under `Packages/HaloML` imports `Hub`
- **THEN** lint guard 6 reports it and `make lint` fails

### Requirement: Opt-in GPU tests
Tests that evaluate MLX on the GPU SHALL run only when `HALO_GPU_TESTS=1` reaches the test process (as `TEST_RUNNER_HALO_GPU_TESTS=1`); MLX tests in a default `make test` SHALL use MLX's CPU device, and no workflow SHALL set the variable.

#### Scenario: Default run skips the GPU spike
- **WHEN** `make test` runs without the variable
- **THEN** the no-copy buffer suite is reported as skipped

### Requirement: Opt-in language model tests
`make test` and CI SHALL run without loading any language model. Tests that load real language models SHALL run only when `HALO_LLM_MODEL_TESTS=1` reaches the test process (as `TEST_RUNNER_HALO_LLM_MODEL_TESTS=1`), SHALL read models only from the installed store without writing to it or downloading, and no workflow SHALL set that variable.

#### Scenario: Default test run
- **WHEN** `make test` runs without the variable on a Mac with a tier default installed
- **THEN** the real-model language suite is reported as skipped and no weights are read

#### Scenario: CI configuration
- **WHEN** the workflow files under `.github/workflows/` are read
- **THEN** none sets `HALO_LLM_MODEL_TESTS`, `TEST_RUNNER_HALO_LLM_MODEL_TESTS`, `HALO_GPU_TESTS` or `TEST_RUNNER_HALO_GPU_TESTS`

### Requirement: Maintainer catalog target
The Makefile SHALL provide `make catalog`, which builds the Debug app with Swift `-O` and C and C++ `-Os` optimization and runs the language model service's gate runner over the installed tier defaults, writes `App/Resources/ModelCatalog.json` and lints it. CI SHALL NOT run it.

#### Scenario: Debug-only runner absent from Release
- **WHEN** a Release build's `HaloLLM` binary is searched for the gate runner's argument names
- **THEN** none is found

#### Scenario: Catalog target listed
- **WHEN** `make docs-check` runs
- **THEN** the `catalog` target named in CLAUDE.md exists in the Makefile
