# Building and testing Halo

## Build from source

Requirements: an Apple silicon Mac on macOS 26.6 or later (what Xcode 27.3 needs; the built app runs on 26.0) with **Xcode 27.3** selected (`xcode-select -p`). Python 3 from macOS is used by the design token generator.

```sh
git clone https://github.com/camkeith/halo.git
cd halo
# If you are reading this on a branch, check out that branch before building.
make bootstrap     # checks the Xcode version, installs the Metal Toolchain and the pinned XcodeGen, generates Halo.xcodeproj
make dev-signing   # optional, recommended: a local signing identity so macOS permissions survive rebuilds
make build         # builds the Debug app into build/DerivedData
make run           # builds and opens Halo
```

`make dev-signing` creates a self-signed code-signing identity ("Halo Local Development") in its own keychain under `~/Library/Developer/HaloDevSigning/`, with a random password in a file only you can read there. It needs no Apple account and no admin rights, never changes your login keychain or trust settings, and adds that keychain to the end of your keychain search list (it prints the list before and after). From then on `make build`, `make run` and `make test` sign Debug builds with that identity, so macOS privacy permissions (Microphone, Accessibility and so on) keep applying after a rebuild. Without it, builds are signed ad hoc and macOS treats every rebuild as a new app. Running it again is safe; `make dev-signing-remove` restores the search list and deletes the keychain and its folder.

Debug builds identify as `io.github.camkeith.halo.dev` (services `.dev.speech` and `.dev.llm`); Release builds keep `io.github.camkeith.halo`. Build and run through `make`: builds started from the Xcode window are signed ad hoc and do not keep permissions. Things to know:

- The first Debug launch after the switch to the `.dev` ids compiles the speech model for the Neural Engine once (about 10 s on an M4 Max); later launches use the cache. The old cache folder `~/Library/Caches/io.github.camkeith.halo.speech` that earlier Debug builds created may be deleted.
- Debug and Release share one model store, so installed models are not downloaded again.
- The certificate is valid until 2036. When it expires, or when you remove and recreate the identity, Debug builds need their macOS permissions granted again once.

At launch Halo pings both services and logs the round trip (subsystem `io.github.camkeith.halo`), and logs one health line of codes (for example `health regime=accessibility mic=granted typing=full hotkey=ready ...`, never a device name or path).

The first launch opens onboarding. To see it again in a Debug build, quit Halo and run `defaults delete io.github.camkeith.halo.dev` (this removes all Debug defaults).

To check which permissions macOS has granted the Debug app without opening System Settings, launch it with `-HaloPermissionProbe <absolute file>`. It writes a JSON object (`microphone`, `accessibilityTrusted`, `listenEventPreflight`, `postEventPreflight`) to that file, prints `probe done` (or `probe failed: <reason>`) and quits, before any service or window starts. It requests nothing. Launch it through `open`, so macOS attributes it to Halo and not to your terminal:

```sh
open -W -n build/DerivedData/Build/Products/Debug/Halo.app --stdout /tmp/probe.log --args -HaloPermissionProbe /tmp/probe.json
cat /tmp/probe.log /tmp/probe.json
```

To run the model check on every installed model without the onboarding window, launch the Debug app with `-HaloSelfTestProbe <absolute file>`. It uses the real speech service, keeps its results in memory (the stored results are untouched), appends one JSON line per model with codes and milliseconds (for example `{"model":"<id>","ok":true,"engine":"ultra","ms":74,"loadMs":1330}`) and quits:

```sh
open -W -n build/DerivedData/Build/Products/Debug/Halo.app --args -HaloSelfTestProbe /tmp/selftest.jsonl
cat /tmp/selftest.jsonl
```

Release builds have no such argument.

`-HaloTapProbe <absolute file>` does the same for Meeting audio: it runs the silent self-test once (a muted tap on Halo's own process), writes `{"buffers":n,"verdict":"granted"}` or `"notGranted"` to that file and quits. On first use it can raise macOS's System Audio Recording prompt. Launch it through `open` in the same way. Release builds have no such argument.

To download the onboarding models (Parakeet Ultra, then s1-mini, about 1.12 GB; keep at least 3 GB free) in a Debug build:

```sh
open build/DerivedData/Build/Products/Debug/Halo.app --args -HaloInstallOnboardingModels YES
log stream --predicate 'subsystem == "io.github.camkeith.halo" AND category == "models"'
```

Models go to `~/Library/Application Support/io.github.camkeith.halo/Models` (interim; they move to the app group container in a later change), excluded from Time Machine. An interrupted download resumes when you run the command again, and every launch re-checks the installed files. Release builds have no such argument. To remove the models, quit Halo and delete that folder.

To write one encrypted library row and one silent second of audio (Debug builds only; Release builds have no such argument):

```sh
open build/DerivedData/Build/Products/Debug/Halo.app --args -HaloSeedStore YES
log stream --predicate 'subsystem == "io.github.camkeith.halo" AND category == "store"'
```

The log line `store opened` names the cipher and the cache cap. It does not name the marker text. A number instead of `YES` writes that many short dictations and no audio. The database is under `~/Library/Application Support/io.github.camkeith.halo.dev/HaloData.noindex`. Quit without granting a permission if onboarding appears.

To download Parakeet v2, the optional English fallback (464 MB), in a Debug build:

```sh
open build/DerivedData/Build/Products/Debug/Halo.app --args -HaloInstallModel parakeet-tdt-v2-coreml
```

The same argument installs the meeting models, `silero-vad-coreml` (the voice detector, 1.1 MB) and `localvqe-coreml` (the echo remover, 19.6 MB).

To try the language model service in a Debug build (Release builds have none of these arguments), install a tier default through Halo's store, then send it a prompt. Each run logs ids, milliseconds, rates and byte counts only (category `llm`); the prompt and the reply go only to the output file:

```sh
open build/DerivedData/Build/Products/Debug/Halo.app --args -HaloInstallModel mlx-community/Qwen3.5-4B-MLX-4bit
open -W -n build/DerivedData/Build/Products/Debug/Halo.app --args -HaloLLMPrompt "Reply with exactly the word OK" -HaloLLMOutput /tmp/llm.json
log stream --predicate 'subsystem == "io.github.camkeith.halo" AND category == "llm"'
```

`-HaloLLMModel <id>` picks another installed model. `-HaloLLMDemo preemption` runs a 16k-token background request and, 1 s later, an interactive one, and logs the preemption and the resume. `-HaloLLMPressure warning` or `critical` makes the service run its memory-pressure handler. `-HaloLLMLoad background-prefill`, `switch-loop`, `load-loop` or `ask-two-streams` (Ask's chat load, also `make g0 G0_LOAD=ask-two-streams`) runs a GPU load until Halo quits, for the dictation-under-load check.

To try the speech service on a recording (Debug builds only; Release builds have none of these arguments), make a 16 kHz mono WAV file and pass it at launch. Halo streams it to `HaloSpeech` at real-time pace, cleans the transcript with the app's cleanup settings and writes the cleaned text next to the file as `<file>.txt`:

```sh
say -o /tmp/u.wav --file-format=WAVE --data-format=LEF32@16000 "The quick brown fox jumps over the lazy dog. Please move the design review to Tuesday at three."
open build/DerivedData/Build/Products/Debug/Halo.app --args -HaloTranscribeFile /tmp/u.wav
log stream --predicate 'subsystem == "io.github.camkeith.halo" AND category == "speech"'
```

`-HaloTranscribeLanguage <code>` picks the language (default `en`; for example `de`, `ja`), and `-HaloTranscribeRepeat <n>` repeats the run, waiting 12 s before each repetition. The log shows which engine served it and one `endOfSpeechToText ms=` line per run, never the text.

Measured end of speech to final text on the dev Mac (Apple M4 Max, 48 GB, macOS 26.1 build 25B78, on AC; an optimized Debug-configuration build, `make build BUILD_SETTINGS='SWIFT_OPTIMIZATION_LEVEL=-O'`; 12 s idle before each run, then the key-down prewarm; n = 20 each):

| Utterance | p50 | p95 |
|---|---|---|
| 6.3 s | 79 ms | 82 ms |
| 2.8 s | 68 ms | 139 ms |

The budget is length-aware ([synthesis section 7](research/00-synthesis.md#7-performance-budgets)): p50 at most 70 ms up to 3 s and at most 85 ms up to 6.5 s, p95 at most 160 ms up to 15 s, on an M4 Max. Methods and conditions are in `openspec/changes/add-speech-service/design.md` (D13).

`make test` never touches the network or that folder. Two opt-in suites check the real Hugging Face downloads and the registry pins (about 4.3 MB, never in CI):

```sh
HALO_NETWORK_TESTS=1 swift test --package-path Packages/HaloModels --filter 'HubNetworkTests|RegistryPinTests'
```

An opt-in suite runs the installed speech models on audio made with `say` (it needs Parakeet Ultra installed; its meeting cases also time the final pass on a 10-minute recording and run the voice detector and the echo remover when they are installed; it reads the store without writing to it and never downloads; never in CI):

```sh
TEST_RUNNER_HALO_MODEL_TESTS=1 make test
```

With s1-mini installed, the same run also sends the 83 cleanup cases in [Evals/cleanup](../Evals/cleanup/README.md) through the cleanup model for each style, checks the gates and writes `build/cleanup-harness/<style>.jsonl`. Add `TEST_RUNNER_HALO_CLEANUP_LATENCY=1` (on AC power, nothing else heavy running, ideally with `BUILD_SETTINGS='SWIFT_OPTIMIZATION_LEVEL=-O'`) to also check cleanup latency. `make test-core` runs the same cases on the rules route, with no model. The same run also checks that Parakeet Ultra passes the model check's sentence, spoken by this Mac's voice into memory.

The model check's real speech synthesis has its own opt-in test (it uses this Mac's system voice and keeps the audio in memory; never in CI): `HALO_SYNTH_TESTS=1 swift test --package-path Packages/HaloPlatform --filter SelfTestSpeechSampleTests`, or `TEST_RUNNER_HALO_SYNTH_TESTS=1 make test`.

Two opt-in suites time library search (p95 under 100 ms over 10,000 seeded items) and the palette's title ranking (p95 under 16 ms per keystroke over 10,000 titles) in temporary stores; CI never runs them:

```sh
HALO_PERF_TESTS=1 swift test --package-path Packages/HaloData --filter SearchPerformanceTests
HALO_PERF_TESTS=1 swift test --package-path Packages/HaloUI --filter TitleMatcherPerformanceTests
```

Three more time the notes editor on a 50,000-word note in optimized builds: a full parse (p95 under 150 ms), typing (p95 under 16 ms per keystroke) and the moment the editor is read-only while Halo writes a note (p95 under 200 ms). CI never runs them:

```sh
HALO_PERF_TESTS=1 swift test -c release --package-path Packages/HaloNotes --filter ParsePerformanceTests
HALO_PERF_TESTS=1 swift test -c release --package-path Packages/HaloUI --filter EditorTypingPerformanceTests
TEST_RUNNER_HALO_PERF_TESTS=1 make test BUILD_SETTINGS='SWIFT_OPTIMIZATION_LEVEL=-O'
```

Two more opt-in suites cover the language model service (never in CI). The first loads the installed language models (Qwen3.5-4B required; it reads the store without writing to it and never downloads); the second checks that MLX wraps Halo's page-aligned buffers on the GPU without a copy:

```sh
TEST_RUNNER_HALO_LLM_MODEL_TESTS=1 make test
TEST_RUNNER_HALO_GPU_TESTS=1 make test
```

Maintainers rebuild the bundled language model catalog with `make catalog`. It builds with `-O` and without MLX's debug checks (`NDEBUG=1`), runs Halo's gate (load, protocol, Ask and notes tests from `Evals/llm-gate/`, and the speed check) on every installed language model Halo offers through the Debug `HaloLLM` service, writes `App/Resources/ModelCatalog.json` and lints it. It takes minutes per model and uses the GPU, so run it on an otherwise idle Mac, never during a latency measurement and never in CI.

`make test` also includes a main-window capture test that needs an awake, unlocked GUI session (CI skips it). If your session cannot have one, skip that test locally:

```sh
TEST_RUNNER_HALO_SKIP_CAPTURE_TESTS=1 make test
```

The app tests do not need Halo to be the frontmost app, so you can keep working in another app while they run: the test host gives itself the state of the frontmost app (`AppTests/TestHostFocus.swift`). Its windows appear briefly, also over an app in full screen, and a test that opens one of Halo's own windows can still take the keyboard for a moment. If a test window still leaves the active Space, the window capture and VoiceOver tree checks report a known issue instead of failing.

The Debug file-transcription harness accepts `-HaloTranscribeInsert YES` with `-HaloTranscribeInsertBundle <expected bundle id>` to exercise insertion into a dedicated test document. The package harness runs as `swift run --package-path Packages/HaloPlatform insbench <command>`. Use `layouts` to inspect paste-key mappings or `fixture` to create a disposable target for insertion tests. `capture --hub` and `capture --paired` time the shared microphone input on a real input device (a few seconds of microphone from your terminal, codes and timings only), and `capture --verdict-real-app <hub.log> <legacy.log>` turns the app's logs from launches with and without `-HaloLegacyCapture YES` into the real-app verdict. The paired dictation check on a synthetic input runs only when asked, never in CI:

```sh
HALO_PAIRED_CAPTURE=1 HALO_PAIRED_OUT=/tmp/paired.jsonl swift test --package-path Packages/HaloPlatform -c release -Xswiftc -enable-testing --filter PairedCaptureCheck
```

A Debug launch with `-HaloLegacyCapture YES` runs dictation on the old capture path for paired real-app measurements; Release builds have no such argument.

The personalization term-recall harness (`add-personalization`) is opt-in and never runs in CI. It needs [uv](https://docs.astral.sh/uv/) (`brew install uv`), Parakeet Ultra and Parakeet CTC 110M installed (Settings › Dictionary, or `-HaloInstallModel parakeet-ctc-110m-coreml` in a Debug build), and about 46 MB of the Earnings-22 dev split from Hugging Face. See [Evals/personalization/README.md](../Evals/personalization/README.md):

```sh
make personalization-eval-data                     # downloads and prepares build/eval/earnings22-dev/
TEST_RUNNER_HALO_MODEL_TESTS=1 make test           # stage 1: hypotheses with and without boosting
HALO_MODEL_TESTS=1 swift test --package-path Packages/HaloPlatform --filter PersonalizationRecallScoreTests   # stage 2: scores and gates
```

The same two stages measure the dictionary recall benchmark (`add-dictionary-recall-bench`): one dictionary of 1,000
saved terms (100 real names of the split's calls and 900 drawn terms), scored for a cold and a warm use history as
hard-term recall, easy-term retention and distractor false alarms. `make personalization-eval-data` writes the
dictionary from the committed indexes (`Evals/personalization/dictionary-dev.json`, no dataset text), and
`make bench-publish RUN=<run> TERMS=build/eval/personalization-report.json` publishes it beside the word error rates.
`make bench-check` runs the drawing's offline checks, and `TermRecallScoringTests` in `HaloPlatformTests` checks the
scoring in every run.

**Window snapshots (Debug).** The registry specifies 911 entries and 1822 PNGs. `make snapshots` builds Debug and writes `build/snapshots/<window>-light.png` and `build/snapshots/<window>-dark.png` for every registered window (the main window, every onboarding step and state, the guide panels, Settings including every language model state, Diagnostics, the Privacy Policy, the Terms, the floating bar and its meeting mode and call offer, the meeting toasts, the live mark family window, the library windows, Dictations, the Notes screens, Vault import and locked-library states, the Calendar section with its popovers and access states, the date picker and meeting pages with fixed sample data, the no-text-field toasts that name Today, the meeting setup window and Settings › Meetings, the Dictionary and Snippets panes with their sheets and alerts, the replacement markers and the personalization toasts and notch fixtures, the notch island states, the About license and acknowledgements, the Terms license excerpt, the Shortcuts step and reference window, including their VoiceOver-reserved states, the model check states, the macOS update note, the damaged model and failed check toasts, the Distribution-only Updates rows and Sparkle notice, and the transcript player's states, the grouped Dictations timeline, the notch membrane's states, a meeting at the notch and its dial; one light PNG and one dark PNG per registered entry), rendered as macOS composites them, glass included. It captures only Halo's own windows and needs no Screen Recording permission. Each appearance is set on the window, not the system. A snapshot shows one key state and none of the system accessibility settings, hover states or the desktop behind the window. The underlying argument is `-HaloSnapshotWindows <absolute folder>`. `make snapshots ONLY=<prefix>[,<prefix>...]` (for example `ONLY=settings-about`) renders only the entries whose name starts with one of the prefixes, through `-HaloSnapshotOnly`; a filter that matches no entry fails the run. A capture that fails (ScreenCaptureKit's `SCStreamErrorDomain` -3811 can come back now and then while other apps capture or take focus) is retried twice after bringing the window back to the front, each retry printing a `snapshot retry` line; a retry that finds the entry's sheet, popover or child window gone (a transient popover closes when Halo loses focus) fails that entry at once instead of capturing the window without it; if every attempt fails, the run stops with `snapshot failed: <entry>-<light|dark>.png: <error> after 3 attempts`. The target launches the app through LaunchServices so its windows are key (active glass, colored traffic lights, graphite selection), prints each file's `key=` state (`key=panel` for a non-activating panel (the Settings guide and the floating bar), which never becomes key by design), asks again for up to 15 seconds when a window is not key, and fails if any window was not key or the run did not finish; run it again without switching apps. One run at a time takes the Mac: a run in another worktree waits for the lock. Snapshots have no window shadow; outside the rounded corners is transparent. Pixels are sRGB, so they compare directly with the design tokens. Capture needs an awake, unlocked GUI session. Release builds have none of it.
Other targets:

| Command | What it does |
|---|---|
| `make dev-signing` | create or reuse the local Debug signing identity and add its keychain to the search list (idempotent) |
| `make dev-signing-remove` | remove the local signing identity, its keychain and folder, and restore the keychain search list |
| `make generate` | regenerate `Halo.xcodeproj` from `project.yml` |
| `make resolve` | create or update the Swift package pins in `Package.resolved` |
| `make test` | run the full test suite through `xcodebuild` |
| `make build-for-testing` | build the app and every test bundle without running them, for a run on another Mac |
| `make test-without-building` | run those products; needs the same checkout path as the build |
| `make test-tsan` | same suite with ThreadSanitizer enabled |
| `make snapshots` | render every registered window in light and dark to `build/snapshots/` (Debug only); `ONLY=<prefix>[,<prefix>...]` renders only the matching entries |
| `make test-core` | run the `HaloCore` package tests with SwiftPM (fast, no Xcode project) |
| `make smoke` | structural checks of the built app: embedded services, bundle ids, signatures, Hardened Runtime, fonts, icon, microphone entitlement and usage string, the meeting usage strings and the calendar entitlement (run it before `make test`) |
| `make lint` | swift-format lint, design token check, brand color check, the Touchstone contrast check and the repository's source guards |
| `make format` | format Swift sources in place |
| `make design` | regenerate the Swift design tokens and accent color from `Design/System/tokens.json` |
| `make docs-check` | check that README.md and CLAUDE.md match the repository |
| `make catalog` | maintainers: run Halo's language model gate on the installed language models with an optimized build and rewrite the bundled catalog (Debug only, needs the models installed) |
| `make llm-latency` | maintainers: time one installed language model in the service (first token, Ask turn, decode rate, memory, longest step) with an optimized build; `MODEL=<id>` and `REPEATS=<n>` (Debug only) |
| `make bench-data` | download pinned public sets from huggingface.co and prepare local clips (network, opt-in) |
| `make bench` | transcribe the selected prepared sets with installed models and score the run (opt-in) |
| `make bench-check` | run offline scoring and publication checks on fixtures (CI) |
| `make bench-publish` | validate a completed run and write aggregate results locally (`TERMS=<report>` adds the dictionary recall figures) |
| `make bench-golden` | regenerate scorer parity fixtures with regex and kaldialign from PyPI through uv (network, opt-in) |
| `make bench-latency` | measure end of speech to insertion in a scratch TextEdit document (opt-in) |
| `make g0` | the dictation-under-load gate: builds an optimized Debug app, makes three spoken fixtures with `say`, runs `G0_PAIRS` (default 200) idle and `G0_LOAD` (default `spin`; `search` indexes for search by meaning and needs its model) dictations in ABBA order into Halo's own test window, and prints the gate report from `build/g0/g0.jsonl`; it takes the screen for about 30 minutes |
| `make vault-acceptance` | run the opt-in Vault scale tests with synthetic notes and versions on an idle Mac on AC power |
| `make corpus-s-nightly` | gates G1 and G2 for Ask's retrieval on a synthetic library; needs the search model and two language models installed, and the GPU for hours ([how](../Evals/brain/README.md)) |
| `make retrieval-eval-add`, `make retrieval-eval-local` | keep your own questions about your own library, then score how often Ask finds the answer; the questions stay encrypted, the result holds counts only ([how](../Evals/retrieval/README.md)) |
| `make g0-check` | self-test of the `make g0` report and gate (`Evals/dictation-load/g0.py selftest`), no app needed; CI runs it |
| `make memory-check` | tests of the memory questions' checker and scorer (`Evals/memory/`), no app, network or model needed; CI runs it |
| `make design-contrast-check` | the contrast checker's own fixture tests (`Scripts/design-contrast/test_check.py`), no app needed; CI runs it |
| `make agent-check` | checks the agent eval fixtures in `Evals/agent/` (unique ids, every named item exists), after its own self-test; no app needed; CI runs it |
| `make personalization-eval-data` | opt-in: download and prepare the Earnings-22 dev split for the term-recall harness, then build its 1,000-term dictionary (needs `uv`; never in CI) |
| `make release-local` | lead only: build Release, sign it with Developer ID, notarize and staple the app and a DMG in `build/release-local/` (needs `TEAM_ID`, `SIGN_IDENTITY` and `NOTARY_PROFILE`; publishes nothing) |
| `make clean` | remove `build/` |

## Benchmarks

Halo measures speech recognition accuracy before and after cleanup on AMI meetings, Earnings-22 calls, Monsoon Indian-English conversations and VoxPopuli speeches. The published results record the test Mac, date, and words scored. The idle-Mac throughput and end-of-speech-to-insertion measurements for these sets are pending, as is the dictionary recall run with 1,000 saved terms (its harness, drawing and offline checks exist; nothing is published until it has run). To reproduce the accuracy run, prepare the package cache with `make build`, install the models, run `make bench-data`, then run `make bench` once per set as shown in the operator guide. The opt-in download is about 4 GB and the prepared clips need another 2 GB. [Results](benchmarks/results.json) · [Methodology](benchmarks/methodology.md) · [Operator guide](../Evals/asr-bench/README.md)

## Website

Halo's website is a static Astro site in `website/`: one page that lets visitors try dictation, the notch, Quick Ask and the floating bar, look around the app's window and calendar, see what works with Wi-Fi off and what uses the internet, ask a question about one project, and read the accuracy figure, the price and answers to common questions, a Privacy Policy and Terms of Service rendered from [docs/legal/privacy.md](legal/privacy.md) and [docs/legal/terms.md](legal/terms.md), and a 404 page. It makes no third-party requests, sets no cookies and runs no analytics: fonts are self-hosted, and its colors, type and motion come from `website/src/styles/tokens.css`, which `make design` generates from `Design/System/tokens.json`. It is served from a private S3 bucket through Amazon CloudFront (Terraform in `infra/website/`), with no access logs. Until Halo has its own domain, the address is the CloudFront URL printed by `terraform output` (`distribution_domain`).

The page's button follows one setting, `channel` in `website/src/site.ts`: `soon` (today, links to this repository), `dmg`, `testflight` or `appstore`. Features a standard build does not have yet are labelled "Coming next" from one switch each in `next`, in the same file. To announce a public build, set that channel's address and the channel, then run `make site-check`, which fails when the address is missing or wrong.

It needs Node 22 (the version in `website/.nvmrc`); npm installs exactly what `website/package-lock.json` pins.

| Command | What it does |
|---|---|
| `make site` | edit the site with a live dev server at `http://127.0.0.1:8787/` |
| `make site-preview` | build the site and serve the build at `http://127.0.0.1:8787/` with the production Content Security Policy |
| `make site-check` | run before a pull request: the token check, the build, `astro check`, then `Scripts/site-check.py` (addresses, the release channel, alt text, links, em dashes, colors, motion, the Content Security Policy, page and JavaScript budgets) |
| `make infra-check` | format and validate the Terraform in `infra/website/` with the pinned Terraform, without touching AWS |
| `make site-deploy` | maintainers only: build with the CloudFront address, upload to S3 and invalidate CloudFront; refuses to run with uncommitted changes or before the infrastructure exists |

## Project documents

- [Licensing](../LICENSING.md) explains who may use Halo for free and how to request a commercial license. See the [license text](../LICENSE).
- [Contributing](../CONTRIBUTING.md) explains how to report issues and the policy on pull requests.
- [Research synthesis and v1 plan](research/00-synthesis.md): decisions, Wispr Flow parity checklist, budgets, risks and the ordered build plan.
- [Design system (Touchstone)](../DESIGN.md)
- [Developer and agent guide](../CLAUDE.md)
- [Privacy Policy](legal/privacy.md) and [Terms of Service](legal/terms.md)
- OpenSpec changes: [`openspec/changes/`](../openspec/changes/)

### Research reports

| Report | Topic |
|---|---|
| [01](research/01-wispr-flow.md) | Wispr Flow feature inventory |
| [02](research/02-dictation-competitors.md) | Dictation app competitors |
| [03](research/03-meeting-notes.md) | Meeting notes apps and information architecture |
| [04](research/04-asr-models.md) | Speech recognition models |
| [05](research/05-local-llm-hf.md) | Local LLMs and Hugging Face integration |
| [06](research/06-agent-graph.md) | Agent, MCP and context graph |
| [07](research/07-macos-integration.md) | macOS integration |
| [08](research/08-build-ship.md) | Build, test and ship |
| [09](research/09-benchmark.md) | Hands-on ASR benchmark |
| [10](research/10-architecture-language.md) | Architecture and language choice |
| [11](research/11-inference-engines.md) | Inference engines |
| [12](research/12-rust-asr-audio.md) | Rust ASR and audio stacks |
| [13](research/13-notch-island.md) | Notch island |
| [14](research/14-second-brain.md) | Second brain: notes, history, temporal graph and the writing agent |
| [15](research/15-always-on-timeline.md) | Proposed always-on source, timeline, forgetting and future connected devices |
| [16](research/16-model-selection.md) | Proposed Settings and Ask model selection, qualification and discovery |

Follow-up studies (`docs/research/gap-*.md`) cover macOS 27.3 permissions, the cleanup model, agent and summary quality, process layout, real meeting audio, data protection, model qualification, MCP hosting, memory budgets, dependency integration, the context graph, personalization, text insertion, long dictation, Command Mode, languages and external access. The synthesis indexes all of them.
