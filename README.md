<p align="center"><img src="Design/Brand/logo/halo-banner.png" alt="Halo" width="640"></p>

# Halo

Halo is a native macOS app for speaking into your Mac. It is planned to do two jobs, fully on your Mac:

1. **Dictation everywhere.** Hold a key, speak, let go, and clean text appears in whatever app you are typing in. It is planned to match Wispr Flow's dictation features without sending your voice anywhere.
2. **Meetings and notes.** Record any call without a bot joining it. Halo writes the transcript, the summary and the action items on your Mac, then lets you ask a local assistant about everything you have said and heard.

> **Status: early development.** Today the repository holds the app scaffold (a native app shell, two background service stubs, the design system and the build tooling) and a model store that downloads and checks the speech and cleanup models. Every feature listed below is **planned** unless it is marked as available. The full plan, with sources, is in [docs/research/00-synthesis.md](docs/research/00-synthesis.md).

## What exists today

- A native Swift app (AppKit lifecycle, SwiftUI views) with a menu bar item and an empty main window in the Touchstone design language.
- Two embedded XPC services, `HaloSpeech` and `HaloLLM`, that answer a health ping. They will host speech recognition and the local language model.
- Pinned ML dependencies linked but not yet used: [FluidAudio](https://github.com/FluidInference/FluidAudio) 0.18.5 and [mlx-swift](https://github.com/ml-explore/mlx-swift) 0.31.4.
- A model store: a registry that pins Parakeet Ultra (Core ML) and s1-mini (Q4_K_M GGUF) to a Hugging Face commit, a size and a SHA-256 for every file; downloads through [swift-huggingface](https://github.com/huggingface/swift-huggingface) 1.0.1 that resume after an interruption; a SHA-256 check of every file at download and again at each launch; and readiness tracking per model (missing, downloading, verifying, ready, failed). The models are not used yet, and there is no onboarding screen yet: a developer starts the download (see [Build from source](#build-from-source)).
- Build, lint, test and docs checks through `make`, and GitHub Actions CI.

## Planned features

### Dictation (planned)

- Push-to-talk (hold Fn), hands-free lock (double-tap Fn), toggle mode, and an always-on mode that only writes into Halo notes.
- **Pause and resume** in the middle of a dictation, without breaking the sentence.
- A small floating bar (and, on Macs with a notch, a notch island) that shows listening, processing, inserted and error states, with Pause and Hide. Hide for an hour, until next launch, or while you present.
- Text inserted into the app you were typing in, with your clipboard restored afterwards. If Halo cannot type somewhere, the text is copied and kept in History, and "paste last" puts it back.
- Cleanup that removes filler words, handles "scratch that" and "actually", formats spoken punctuation and lists, and matches casing and spacing to the text around the cursor. Terminals and code editors skip the cleanup model and get rule-based cleanup only.
- A personal dictionary, corrections Halo learns from, and snippets.
- History of every dictation, with the raw transcript, the cleaned text, audio replay and retry.
- Command Mode and Transforms: edit selected text by voice, with a preview of the change before it is applied (16 GB Macs and up).
- Languages: English, German, French, Spanish, Portuguese, Italian and Dutch at launch; more European languages, Japanese and Mandarin in beta.

### Meetings and notes (planned)

- Bot-free recording of your microphone and the call's audio as two separate tracks.
- Live captions, then an accurate transcript after the call, with speaker labels.
- Summaries from templates: TL;DR, decisions with quotes, and action items with owners and due dates, each linked back to the moment in the transcript.
- Calendar integration, a notification when a call starts (Halo never records on its own), and export to Markdown and PDF.
- A library with Timeline, List, Calendar, Board and Graph views, full-text search, folders, tags and People pages.

### Local assistant (planned)

- Ask questions across your meetings, notes and dictations, with citations.
- Built-in tools plus your own [MCP](https://modelcontextprotocol.io) servers. Actions that change something ask first by default; sending, posting, writing or deleting on a remote service always asks.
- Swap in other models from Hugging Face. Halo tests each model on your Mac before it is used for a job.
- Optional read-only access for other assistants through a local MCP server, off by default.

## Privacy and local-first

Halo is designed so your voice and your words never leave your Mac.

- Speech recognition, cleanup, summaries, the assistant and search are planned to run on your Mac. There is no account, no cloud processing and no telemetry.
- The library is planned to be encrypted on disk (SQLCipher, with the key in the macOS keychain), and deleting a recording destroys its key.
- The only planned network traffic is downloading models you choose, update checks you can turn off, and tools you connect yourself. An Offline switch blocks all of it.
- Today the only network traffic is a model download that a developer starts with a launch argument (below), sent to `huggingface.co` without any token. A plain launch makes no request.
- Halo reads the text around your cursor once per dictation, only when you allow it, and does not keep it. It never takes screenshots and never records the screen.

Details and sources: [Privacy model](docs/research/00-synthesis.md#8-privacy-model).

## System requirements

Today's build targets macOS 26.0 on Apple silicon (arm64 only). The memory, disk and model figures below are for the planned features.

| | Requirement |
|---|---|
| macOS | 26.0 or later (26.2 or later recommended for assistant features). macOS 27 supported. |
| Mac | Apple silicon (M1 or later). Intel Macs are not supported. |
| Memory | 8 GB works for dictation and meetings; 16 GB or more recommended for the assistant and Command Mode. |
| Disk | about 1.7 GB for speech and cleanup models; 3 to 21 GB more for an assistant model, depending on your Mac's memory. |

Halo will pick models for your Mac's memory. Planned defaults:

| Memory | Speech | Cleanup | Assistant and summaries |
|---|---|---|---|
| 8 GB | Parakeet Ultra (Core ML) | s1-mini | Qwen3.5-4B for notes after calls; assistant off by default |
| 16 GB | Parakeet Ultra | s1-mini | Qwen3.5-4B |
| 32 GB | Parakeet Ultra | s1-mini | Qwen3.5-9B |
| 48 GB or more | Parakeet Ultra | s1-mini | Qwen3.6-35B-A3B |

Models download on first run and are never bundled with the app. Model credits and licenses will be listed in the app's About window; for example, the cleanup model is "S1-mini by Superwhisper" (Apache-2.0).

## Build from source

Requirements: an Apple silicon Mac on macOS 26.0 or later with **Xcode 26.0.1** selected (`xcode-select -p`). Python 3 from macOS is used by the design token generator.

```sh
git clone https://github.com/camkeith/halo.git
cd halo
make bootstrap   # checks the Xcode version, installs the Metal Toolchain and the pinned XcodeGen, generates Halo.xcodeproj
make build       # builds the Debug app into build/DerivedData
make run         # builds and opens Halo
```

At launch Halo pings both services and logs the round trip (subsystem `io.github.camkeith.halo`).

To download the onboarding models (Parakeet Ultra, then s1-mini, about 1.12 GB; keep at least 3 GB free) in a Debug build:

```sh
open build/DerivedData/Build/Products/Debug/Halo.app --args -HaloInstallOnboardingModels YES
log stream --predicate 'subsystem == "io.github.camkeith.halo" AND category == "models"'
```

Models go to `~/Library/Application Support/io.github.camkeith.halo/Models` (interim; they move to the app group container in a later change), excluded from Time Machine. An interrupted download resumes when you run the command again, and every launch re-checks the installed files. Release builds have no such argument. To remove the models, quit Halo and delete that folder.

`make test` never touches the network or that folder. Two opt-in suites check the real Hugging Face downloads and the registry pins (about 1.3 MB, never in CI):

```sh
HALO_NETWORK_TESTS=1 swift test --package-path Packages/HaloModels --filter 'HubNetworkTests|RegistryPinTests'
```

Other targets:

| Command | What it does |
|---|---|
| `make generate` | regenerate `Halo.xcodeproj` from `project.yml` |
| `make resolve` | create or update the Swift package pins in `Package.resolved` |
| `make test` | run the full test suite through `xcodebuild` |
| `make test-core` | run the `HaloCore` package tests with SwiftPM (fast, no Xcode project) |
| `make smoke` | structural checks of the built app: embedded services, bundle ids, signatures, Hardened Runtime, fonts, icon (run it before `make test`) |
| `make lint` | swift-format lint, design token check, brand color check and the repository's source guards |
| `make format` | format Swift sources in place |
| `make design` | regenerate the Swift design tokens and accent color from `Design/System/tokens.json` |
| `make docs-check` | check that README.md and CLAUDE.md match the repository |
| `make clean` | remove `build/` |

Release builds, signing, notarization and the DMG are planned (`add-release-pipeline`). Builds from source are signed ad hoc for now.

## Project documents

- [Research synthesis and v1 plan](docs/research/00-synthesis.md): decisions, Wispr Flow parity checklist, budgets, risks and the ordered build plan.
- [Design system (Touchstone)](DESIGN.md)
- [Developer and agent guide](CLAUDE.md)
- OpenSpec changes: [`openspec/changes/`](openspec/changes/)

### Research reports

| Report | Topic |
|---|---|
| [01](docs/research/01-wispr-flow.md) | Wispr Flow feature inventory |
| [02](docs/research/02-dictation-competitors.md) | Dictation app competitors |
| [03](docs/research/03-meeting-notes.md) | Meeting notes apps and information architecture |
| [04](docs/research/04-asr-models.md) | Speech recognition models |
| [05](docs/research/05-local-llm-hf.md) | Local LLMs and Hugging Face integration |
| [06](docs/research/06-agent-graph.md) | Agent, MCP and context graph |
| [07](docs/research/07-macos-integration.md) | macOS integration |
| [08](docs/research/08-build-ship.md) | Build, test and ship |
| [09](docs/research/09-benchmark.md) | Hands-on ASR benchmark |
| [10](docs/research/10-architecture-language.md) | Architecture and language choice |
| [11](docs/research/11-inference-engines.md) | Inference engines |
| [12](docs/research/12-rust-asr-audio.md) | Rust ASR and audio stacks |
| [13](docs/research/13-notch-island.md) | Notch island |

Follow-up studies (`docs/research/gap-*.md`) cover macOS 27.3 permissions, the cleanup model, agent and summary quality, process layout, real meeting audio, data protection, model qualification, MCP hosting, memory budgets, dependency integration, the context graph, personalization, text insertion, long dictation, Command Mode, languages and external access. The synthesis indexes all of them.

## License

No license has been chosen yet, so all rights are reserved for now. Third-party fonts (Archivo, Martian Mono) are under the SIL Open Font License.
