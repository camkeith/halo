# Gap research: does Halo's Swift stack build, sign and run as one product, and do the Swift paths match the Python proxies?

Research date: 2026-12-01 (measurements 04:20 to 06:20 PST). Machine: Apple M4 Max (12 P + 4 E cores, 40-core GPU), 48 GB, macOS 26.1 (25B78), Xcode 26.0.1 (17A400, Swift 6.2.0), Metal Toolchain 17A324 installed. No Developer ID identity is installed (`security find-identity -v -p codesigning` reports 0 valid identities).

Scope: the eight checks (a) to (h) of the "Swift stack parity and integration" gap. The machine could not be upgraded, so the target toolchain was approximated. I used the open-source Swift 6.4.2 toolchain, which swift.org lists as the Swift of Xcode 27.2, together with Xcode 26.0.1's macOS 26.0 SDK and Metal Toolchain. The app plus XPC layout was built with Xcode 26.0.1 and the newest MLX that it can build. Section 1 says exactly what this does and does not prove.

Confidence tags: **[H]** measured here or read from primary source; **[M]** measured with a named confound, or one credible secondary source; **[L]** inference. "Measured" means run on this machine today. The machine was shared with other research agents the whole time (1-minute load average 5 to 125, other processes used about 85% of GPU time during the embedding runs, and free disk fell to 17 GB). Latency numbers are therefore paired comparisons on a busy machine, not quiet-machine numbers.

Artifacts: `/private/tmp/claude-501/-Users-cameronkeith--paradev-projects-notwsprflow/a7855bd6-8353-4468-90d0-3370ca59e796/scratchpad/bench/gap-swift-stack-parity-integration/` (section 15 lists every file).

---

## TL;DR

1. **The full planned dependency set resolves, compiles, links into one binary and runs with Swift 6.4.2 [H].** The set is mlx-swift 0.33.0, mlx-swift-lm 3.33.0, FluidAudio 0.18.5 with NemoTextProcessing, MCP swift-sdk 0.12.1, swift-huggingface 1.0.1, swift-transformers 1.4.0, GRDB 7.12.1 forked for SQLCipher 4.20.0, KeyboardShortcuts 3.1.0, Sparkle 2.10.1 and the llama.cpp b12887 XCFramework. Resolution produced 21 pins with no conflicts. The release build took 7 min 14 s. The binary ran an MLX GPU op, NeMo ITN (`"twelve dollars"` became `$12`), SQLCipher 4.20.0, MCP, Sparkle, KeyboardShortcuts and llama.cpp. MCP's branch-pinned `swift-docc-plugin` dependency was pruned, so it did not block a version-pinned resolve.
2. **Xcode 26.0.1 fails this graph for three independent reasons, not one [H].** First, mlx-swift 0.33 needs tools 6.3 (already known). Second, **swift-log 1.17.x** (2026-11-04 onward, pulled in by MCP) uses `@nonexhaustive`. That attribute needs Swift 6.2.3 (SE-0487), so it fails on Swift 6.2.0 even though swift-log declares tools-version 6.2. Third, **Xcode 26.0.1 ignores package traits**, so FluidAudio's default traits (`NemoTextProcessing`, `Diarizer`, `TTS`) are silently compiled out. In the Xcode build, NeMo ITN became a passthrough (`isNativeAvailable == false`, zero `nemo_*` symbols). Diarization code under `#if Diarizer` was also dropped. SwiftPM on the command line enables default traits. Upgrade to Xcode 27.2 and add a test that asserts these features are present.
3. **(b) SQLCipher stays the SQLite that GRDB uses, even with Apple's libsqlite3 in the same process [H].** This held in a hardened-runtime app where CoreData loads `/usr/lib/libsqlite3.dylib` (and `PoirotSQLite`). `PRAGMA cipher_version` returned `4.20.0 community`, the file header was not plaintext, and a planted marker string was absent from the file. It also held with a second target in the same binary linking `-lsqlite3`. That case is still a trap, because link order decides which library each symbol binds to. With `-lsqlite3` placed before `-framework SQLCipher`, every `sqlite3_*` symbol bound to the system library (3.51.0), `sqlite3_key` returned 21 and the database was **plaintext**. CI must check the symbol bindings, not only the file header.
4. **(c) MLX finds its metallib inside an XPC service [H].** Xcode copies `mlx-swift_Cmlx.bundle` into `HaloLLM.xpc/Contents/Resources/`, and a GPU op ran inside the service. This was tested with mlx-swift 0.31.4, the newest that Xcode 26.0.1 builds. Reading the 0.33.0 source (mlx `36969c09`) shows the search order still covers that location, now with an extra `../Resources/mlx-swift_Cmlx.bundle/...` path next to the binary. Under Swift 6.4.2, SwiftPM's Swift Build compiled the Metal kernels itself.
5. **(d) The official llama.cpp XCFramework does NOT reproduce the Python cleanup latency. It was 6x to 10x slower [H].** In eight paired runs, Swift with the official b12887 XCFramework took 1,587 to 2,457 ms end-to-end p50, against 192 to 271 ms for Python llama-cpp-python 0.3.38 at the same moment. The cause is the official framework's arm64 kernels: the hot Q4_K/Q6_K routines contain **zero `sdot` instructions** (it is built with `GGML_NATIVE=OFF` and no ARM arch flags), while a source build has 16 to 128. **Swift calling a source build of the same b12887 tag, with Apple CPU variants (`GGML_BACKEND_DL` + `GGML_CPU_ALL_VARIANTS`), matched Python**: 220 to 403 ms against 192 to 271 ms in the same pairs. Its outputs were identical to Python's for **83/83** cases. Ship a custom llama.cpp build, not the release XCFramework.
6. **(e) mlx-swift-lm 3.33.0's `ToolCallProcessor` reproduces Python mlx-lm 0.32.2's parses [H].** I replayed 1,511 recorded S2 model outputs. Qwen gave identical results on 955/955 steps. Gemma 4 unconstrained gave identical results on 272/272 steps. On the constrained Gemma 4 outputs, Swift's parser is more tolerant than Python's and accepts `{\n key:` (32 steps). On the same text, valid-call rates would rise from 71 to 83% to 86 to 100%. Streaming in 1 to 6 character chunks gave the same result as parsing whole text. Swift's default validation is permissive, so use `.strict`.
7. **(e) Gemma 4 26B-A4B (MoE) now loads structurally in mlx-swift-lm 3.33.0 [M].** All 1,339 sanitized tensors matched the model, including 270 expert and 150 router tensors, under `update(verify: .all)`. That is the step where 3.31.4 threw `unhandledKeys([experts, router, ...])`. The check used the real config and real safetensors headers with sparse zero data. No inference with real weights was run (15.4 GB, disk too full).
8. **(f) EmbeddingGemma 2 (bf16) through MLXEmbedders 3.33.0 ran at about 29 to 39 documents/s (4.3k to 5.8k tokens/s) at batch 16 for ~151-token chunks [M].** It ran at about 11 documents/s at batch 1, and a 16-token query took 45 to 52 ms p50. Peak MLX memory was 2.3 GB. Other processes used about 85% of GPU time during these runs, so treat these as lower bounds. Vectors are 768-d and unit-norm.
9. **(g) `swift test` with an MLX GPU test passes under Swift 6.4.2 with mlx-swift 0.33.0 [H].** The mlx#4527 fix (merged 2026-10-05) is in 0.33.0's MLX core. mlx-swift issue #460 is still open on GitHub, but the bug it describes did not reproduce.
10. **(h) Signing: an ad-hoc, hardened-runtime local build with embedded third-party frameworks does not launch [H].** dyld refused `SQLCipher.framework` ("mapping process and mapped file (non-platform) have different Team IDs"), even though Xcode had re-signed it ad-hoc. Local and CI builds of the real layout need an Apple Development or Developer ID identity, or a Debug-only `disable-library-validation` entitlement. Real notarization could not be run (no Developer ID on this machine). A pre-notarization lint of all 10 Mach-O files is in section 10. Sparkle's four helpers stay ad-hoc after a normal build, which matches Sparkle's docs; only Archive + Export re-signs them.
11. **Cleanup model hosting (an open conflict) [M].** llama.cpp initializes the Metal device in-process even with `n_gpu_layers = 0`. It compiles the embedded Metal library and creates a residency set with a 180 s keep-alive. Build the cleanup engine **CPU-only (`GGML_METAL=OFF`)**. Do not put it in the killable `HaloLLM.xpc`. Host it in `HaloSpeech.xpc` (resident, already on the dictation hot path) or in the app.

---

## 1. Method, and what this machine can and cannot prove

| Check | What I did | Stands in for the upgraded machine? |
|---|---|---|
| (a) Graph resolves and links | `swift package resolve` and `swift build -c release` with **open-source Swift 6.4.2** (`swift-6.4.2-RELEASE`, Developer ID-signed pkg, notarized, expanded into scratch, not installed). swift.org's release API lists 6.4.2 (2026-10-29) as the Swift of **Xcode 27.2**. It used Xcode 26.0.1's macOS 26.0 SDK and Metal Toolchain 17A324. Also built the app + 2 XPC layout with **Xcode 26.0.1** (newest buildable MLX: 0.31.4). | Mostly. Same compiler and SwiftPM as Xcode 27.2. Differences: the macOS 26.0 SDK instead of 27.2, and Xcode's own build system and package integration were not exercised at 27.2. |
| (b) SQLCipher vs system SQLite | SwiftPM CLI tests (Swift 6.2), a clang link-order demo, and a hardened-runtime Xcode app with CoreData | Yes. The mechanism is the linker and dyld, not the toolchain. |
| (c) metallib in XPC | Xcode 26.0.1 app with `HaloLLM.xpc` (mlx-swift 0.31.4), plus a source read of the 0.33.0 lookup and a SwiftPM 6.4.2 build | Partly. Xcode copy behavior was observed at 26.0.1, and the 0.33 lookup was read from source. |
| (d) s1-mini CPU from Swift | Swift harness (a twin of `run_llama.py`) against the official b12887 XCFramework and against a source build of b12887; paired with Python | Yes. Plain C API, toolchain-independent. |
| (e) Parser parity, Gemma 4 MoE | 3.33.0 tool-parser sources compiled standalone, replaying the recorded S2 texts; structural load of the Gemma 4 MoE with Swift 6.4.2 | Parser: yes. MoE: structural only. |
| (f) EmbeddingGemma 2 | MLXEmbedders 3.33.0 under Swift 6.4.2 | Yes, but on a contended GPU. |
| (g) `swift test` + MLX | Swift Testing test under Swift 6.4.2 | Mostly (OSS toolchain, 26.0 SDK). |
| (h) Notarization | Pre-notarization lint, `syspolicy_check`, ad-hoc launch tests | **No.** This needs a Developer ID identity and notarytool credentials. |

Network note: SwiftPM's own binary-artifact download stalled in this sandbox (Swift 6.2 and 6.4.2 alike, with and without `--disable-keychain`). `curl` and a plain `URLSession` download of the same URLs succeeded in 1.7 to 15 s. I therefore downloaded the four artifacts with curl and **verified each SHA-256 against the checksum pinned in its manifest**: SQLCipher `1505174f...d747`, Sparkle `4c2e48a3...022a`, NemoTextProcessing `fdfebc5c...e851`, llama b12887 `fd7fa6f5...57cc0`. The last also matches GitHub's asset digest and `swift package compute-checksum`. I then served them through local git mirrors. The `url:`/`checksum:` download path itself was not exercised end to end here. I treat that stall as a sandbox artifact [M], not a Halo risk.

## 2. Verdicts

| # | Question | Verdict | Confidence |
|---|---|---|---|
| a | Does the full set resolve and link? | **Yes with Swift 6.4.2** (21 pins, one binary, all modules exercised). **No with Xcode 26.0.1**: tools 6.3, plus swift-log 1.17 needs Swift 6.2.3, plus traits are ignored. | H |
| b | Is SQLCipher the SQLite actually used? | **Yes** in every Halo-shaped configuration tested. A link-order trap exists and needs a CI guard. | H |
| c | Does MLX find its metallib in `HaloLLM.xpc`? | **Yes** (tested on 0.31.4; the 0.33.0 lookup read from source covers it). | H (0.31.4), M (0.33.0 in Xcode 27.2) |
| d | s1-mini Q4_K_M CPU from Swift vs Python's 85 to 132 ms | **Official XCFramework: no** (6x to 10x slower). **Source build with Apple CPU variants: yes** (paired parity, identical outputs). | H |
| e | ToolCallProcessor S2 parity; Gemma 4 MoE loads | **Parity** (Qwen exact; Gemma more tolerant when constrained). **MoE loads structurally.** | H / M |
| f | EmbeddingGemma 2 throughput | About 29 to 39 docs/s at batch 16, 45 to 52 ms per query, on a contended GPU | M |
| g | `swift test` with MLX under Swift 6.4 | **Passes** | H |
| h | Notarization of every embedded binary | **Not testable here.** Lint is clean apart from the expected local-build items; ad-hoc launches fail library validation. | M |

## 3. (a) The combined dependency graph

### 3.1 What resolved (Swift 6.4.2)

| Package | Version (date) | Manifest tools | License | Notes |
|---|---|---|---|---|
| ml-explore/mlx-swift | 0.33.0 (2026-10-27) | 6.3 (experimentalCGen) | MIT | MLX core submodule `36969c09` (2026-10-14) |
| ml-explore/mlx-swift-lm | 3.33.0 (2026-11-17) | 6.2 | MIT | `MLXCXGrammar` uses `unsafeFlags(["-w"])`; allowed because SwiftPM stops treating flags as unsafe at tools 6.2 ([issue #518](https://github.com/ml-explore/mlx-swift-lm/issues/518); SwiftPM `PackageBuilder`) |
| FluidInference/FluidAudio | 0.18.5 (2026-11-29) | 6.0, plus `Package@swift-6.2.swift` with traits | Apache-2.0 | `NemoTextProcessing` = text-processing-rs v0.3.4 (2026-11-13, Apache-2.0) |
| modelcontextprotocol/swift-sdk | 0.12.1 (2026-05-07) | 6.1 | MIT | Depends on `swift-docc-plugin` **branch main**, swift-nio, swift-log, swift-system, eventsource |
| huggingface/swift-huggingface | 1.0.1 (2026-11-18) | 6.1 | Apache-2.0 | `Xet` is an opt-in trait; swift-xet, Replay and async-http-client were pruned |
| huggingface/swift-transformers | 1.4.0 (2026-11-02) | 5.9 | Apache-2.0 | Accepts swift-huggingface `0.8.1..<2.0.0` |
| groue/GRDB.swift (fork) | 7.12.1 (2026-11-30) | 6.1 | MIT | Forked per the "GRDB+SQLCipher" comments in its `Package.swift` (8 lines) |
| sqlcipher/SQLCipher.swift | 4.20.0 (2026-10-27), upstream tag commit `e7415c5e` | 6.0 | BSD-style | Binary XCFramework, Developer ID-signed by Zetetic (PD7G6HRMGV) |
| sindresorhus/KeyboardShortcuts | 3.1.0 (2026-09-11) | 6.2 | MIT | |
| sparkle-project/Sparkle | 2.10.1 (2026-10-25) | 5.5 | MIT-style | Binary XCFramework |
| ggml-org/llama.cpp XCFramework | b12887 (2026-12-01 03:26 UTC, commit `e89795bf`) | binary | MIT | SHA-256 `fd7fa6f5df15...57cc0` |

Transitive pins: swift-nio 2.105.3, swift-log 1.17.2, swift-system 1.9.0, swift-atomics 1.3.1, swift-collections 1.7.7, swift-crypto 4.5.2, swift-asn1 1.7.5, swift-jinja 3.2.1, yyjson 0.13.0, EventSource 1.6.1, swift-numerics 1.1.1, swift-syntax 603.0.2. That makes **21 pins**. `swift-docc-plugin` (MCP's branch dependency) and `swift-argument-parser` (mlx-swift examples) are not pinned, because SwiftPM prunes dependencies that no product in use needs. No "unstable-version" error occurred. [H]

### 3.2 Build and run (Swift 6.4.2, `swift build -c release`)

- 1,080 build steps in 7 min 14 s on the busy machine. The single executable is 81 MB. The Metal kernels were compiled by Swift Build into `.build/out/Products/Release/mlx-swift_Cmlx.bundle/Contents/Resources/default.metallib`. [H]
- Runtime output: `MLX GPU op ok: [2.0, 4.0, 6.0] device: gpu`; `GRDB cipher_version: 4.20.0 community`; MCP client created; Sparkle bundle `org.sparkle-project.Sparkle` loaded; KeyboardShortcuts OK; `TextNormalizer native available: true`; `normalizeSentence("...march third at two thirty pm and costs twelve dollars")` returned `"...march 3 at 02:30 p.m. and costs $12"`; HubClient and AutoTokenizer linked; LLM and embedder factories linked. [H]
- Exported-symbol overlap between the statically linked MLX image and `llama.framework`: **1 symbol** (`std::piecewise_construct`, weak). MLX's own GGUF reader is not exported, so MLX and llama.cpp can share a process. [H]
- NemoTextProcessing is a 62.8 MB universal Rust staticlib (rustc 1.100, LLVM 23). Its std objects carry embedded `__LLVM,__bitcode`, which Xcode 26.0.1's `nm` cannot read ("Unknown attribute kind (102)"). `ld` links the Mach-O code anyway, and the final binary has **no `__LLVM` segment**. FluidAudio's manifest warns against linking a second Rust runtime into the same binary (#880, #888). Halo has no other Rust staticlib, and `HaloSpeech.xpc` isolates it anyway. [H]

### 3.3 Integration surprises found on the way

1. **swift-log 1.17.0+ breaks Swift 6.2.0 [H].** `StreamLogHandler.swift:291: error: unknown attribute 'nonexhaustive'`. SE-0487 "Nonexhaustive enums" is "Implemented (Swift 6.2.3)" ([proposal](https://github.com/swiftlang/swift-evolution/blob/main/proposals/0487-extensible-enums.md)). swift-log 1.16.2 does not use it; 1.17.0 (2026-11-04) does. The manifest still says `swift-tools-version:6.2`, so **SwiftPM's tools-version gate does not protect you**: it resolves the newest swift-log and then fails to compile. Pinning `swift-log` to 1.16.2 fixed the Xcode 26.0.1 build. Under Swift 6.4.2 it compiles. Expect this kind of drift again: the effective toolchain floor is set by transitive packages, not by declared tools versions.
2. **Xcode 26.0.1 has no package-trait support [H].** FluidAudio was compiled with only `-DSWIFT_PACKAGE -DXcode`, with no `Diarizer`, `TTS` or `NemoTextProcessing` conditions. In the resulting `HaloSpeech.xpc`, `TextNormalizer.shared.isNativeAvailable == false`, `nemo_*` symbols were absent and ITN returned its input unchanged. Under `swift build`, the same package version enabled all three default traits. A forum report says package trait support arrived in **Xcode 26.4**, with its own bug where `traits: []` was ignored in a workspace ([forum 820911](https://developer.apple.com/forums/thread/820911), Mar 2026) [M]. **This has not been verified on Xcode 27.2.** If traits regress, Halo silently loses ITN and diarization. A startup self-check plus a unit test must assert `TextNormalizer.shared.isNativeAvailable` and the presence of the `Diarizer` APIs.
3. **llama.cpp's C API is mid-migration at b12887 [H].** `llama_decode`, `llama_batch_get_one`, `llama_batch_init` and `llama_encode` are `DEPRECATED` in favor of `llama_batch_ext_*` and `llama_process`. A Swift wrapper written today will need rework within a few b-tags. Pin the b-tag and keep the wrapper small.
4. **The official llama.cpp XCFramework has packaging quirks [H].** It ships only macOS (arm64 + x86_64) and iOS slices. The macOS framework is linker-signed ad-hoc (`Identifier=stripped_lib`), and the XCFramework itself is unsigned. Every release has `CFBundleShortVersionString 1.0` and `CFBundleVersion 1`. The install name is `@rpath/llama.framework/Versions/Current/llama`. It is built `minos 13.3`, SDK 26.4. The performance problem is in section 6.

## 4. (b) SQLCipher next to the system SQLite

| Test | Result |
|---|---|
| SwiftPM executable, forked GRDB + SQLCipher 4.20.0, CoreData SQLite store in the same process (Swift 6.2) | `cipher_version=4.20.0 community`, `sqlite_version=3.54.1`, `cipher_provider=commoncrypto`, FTS5 works, header `ba7b502c...` (not plaintext), marker string absent. Loaded images: `SQLCipher.framework`, `/usr/lib/libsqlite3.dylib`, `CoreData`, `PoirotSQLite`. `sqlite3_open_v2` resolves to `SQLCipher.framework`. **PASS** [H] |
| Same, plus a C target in the same binary with `linkedLibrary("sqlite3")`, in both dependency orders | All `sqlite3_*` imports in the image bind `(from SQLCipher)`; the C code that expected system SQLite silently got SQLCipher (libversion 3.54.1). **PASS for Halo's DB**, but a dependency that relies on Apple's build (for example its `see-cccrypt` codec) would silently change behavior. [H] |
| clang, `-framework SQLCipher -lsqlite3` vs `-lsqlite3 -framework SQLCipher` | SQLCipher first: `cipher_version=4.20.0`, header encrypted. **System first: `libversion=3.51.0`, `sqlite3_key rc=21`, `cipher_version=(none)`, header `SQLite format 3` (PLAINTEXT).** [H] |
| Xcode 26.0.1 app, hardened runtime, CoreData + GRDB/SQLCipher in the app process | `cipher_version=4.20.0 community header_plaintext=false libsqlite3_loaded=true`. **PASS** [H] |

Why it works: Mach-O two-level namespace binds each imported symbol to one specific dylib at link time, so CoreData's use of libsqlite3 cannot redirect GRDB's calls. The risk is entirely at link time. If anything earlier in the link line provides `sqlite3_*` (a target that links `sqlite3`, a module map with `link "sqlite3"`, or stock GRDB's `GRDBSQLite` system library), the whole image binds to the system library and `PRAGMA key` silently does nothing. Two copies of SQLite also must never open the same file, because POSIX advisory locks are per process ([SQLite: How To Corrupt, 2.2.1](https://www.sqlite.org/howtocorrupt.html)).

Guard for CI: `nm -m <every Halo Mach-O> | grep ' _sqlite3_open_v2 '` must show `(from SQLCipher)`. The startup self-check and tests must also confirm `PRAGMA cipher_version` is non-empty and that the first 16 bytes of `halo.db` are not `SQLite format 3`.

## 5. (c) MLX's metallib inside `HaloLLM.xpc`

- **Observed (Xcode 26.0.1, mlx-swift 0.31.4) [H]:** Xcode placed the resource bundle at `HaloInt.app/Contents/XPCServices/HaloLLM.xpc/Contents/Resources/mlx-swift_Cmlx.bundle/Contents/Resources/default.metallib`. The XPC service ran an MLX reduction on `Device(gpu, 0)` with `Bundle.main` = the XPC bundle. The first call took 706 ms (library load plus kernel compile). The app executable does not link MLX and contains no metallib.
- **Lookup order in mlx-swift 0.33.0** (`mlx/backend/metal/device.cpp` at `36969c09`) [H]:
  1. `GPU.metallib` override (Swift API since 0.32.2).
  2. `mlx.metallib` next to the image that contains MLX (`current_binary_dir()` uses `dladdr`, so for a static link it is `HaloLLM.xpc/Contents/MacOS/`).
  3. `Resources/mlx.metallib` relative to that directory.
  4. **New in this line (mlx PR #4527):** `../Resources/mlx-swift_Cmlx.bundle/Contents/Resources/default.metallib` relative to the binary. In an XPC service this is exactly where Xcode puts the bundle.
  5. SwiftPM bundle search via `Bundle.main` and `Bundle.allBundles` resource URLs, which also finds it.
  6. Framework resources, then the compile-time `METAL_PATH`.
- **Recommendation [M]:** link MLX only into `HaloLLM.xpc` (as gap-runtime-process-topology says), and set `GPU.metallib` explicitly to `Bundle.main.url(forResource:...)` at service start, so the path never depends on search order. Add a launch self-test that runs one GPU op and reports failure over XPC.

## 6. (d) s1-mini Q4_K_M on the CPU through llama.cpp, from Swift

### 6.1 Method

`s1bench` (Swift) mirrors `run_llama.py` from gap-cleanup-model-hot-path exactly:
- Settings: `n_gpu_layers=0`, `n_ctx=2048`, `n_batch=n_ubatch=512`, flash attention disabled (llama-cpp-python's default), `offload_kqv=false`, `op_offload=false`, greedy sampling, max tokens = 1.5 x input + 32.
- Prompt and cases: the system-prompt prefix is evaluated once, the same 83 cases are used, and the prompt rendering and post-processing are the same.
- One difference: Swift resets the KV cache by trimming back to the prefix (`llama_memory_seq_rm`) instead of `save_state`/`load_state`. Both happen outside the timed region.
- Model: `superwhisper/s1-mini-GGUF` `s1-mini-q4_k_m.gguf`, SHA-256 `3b41ebe2...c634` (matches the HF LFS oid, and the file the cleanup report used).
- Engines:
  - **xcf**: the official `llama-b12887-xcframework.zip`.
  - **var**: llama.cpp b12887 built from source with `GGML_BACKEND_DL=ON GGML_CPU_ALL_VARIANTS=ON GGML_NATIVE=OFF GGML_METAL=ON GGML_BLAS=ON`. This produces `libggml-cpu-apple_m1.so` (dotprod), `apple_m2_m3` (adds i8mm) and `apple_m4` (adds SME), loaded with `ggml_backend_load_all_from_path`.
  - **py**: llama-cpp-python 0.3.38 (PyPI 2026-11-23), built from source on this machine (NEON, DOTPROD, MATMUL_INT8, SME).
- Runs were interleaved xcf, var, py for 4 and 8 threads, repeated twice. Metric: the cleanup report's "dictations of 25 words or fewer" (79 of 83 cases).

### 6.2 Results (ms, TTFT p50 / end-to-end p50 / end-to-end p95, cases of 25 words or fewer)

| Threads, rep (load avg) | Swift + official XCFramework | Swift + source build (Apple CPU variants) | Python llama-cpp-python | var / py e2e |
|---|---|---|---|---|
| 4, r1 (7 to 10) | 1,288 / 1,818 / 3,146 | 126 / 220 / 392 | 101 / 192 / 321 | 1.15 |
| 4, r2 (13 to 20) | 1,699 / 2,439 / 4,215 | 153 / 289 / 478 | 141 / 271 / 446 | 1.07 |
| 8, r1 (9 to 20) | 1,112 / 1,587 / 2,453 | 109 / 245 / 523 | 115 / 260 / 692 | 0.94 |
| 8, r2 (13 to 30) | 1,548 / 2,457 / 4,723 | 170 / 403 / 1,000 | 100 / 240 / 622 | 1.68 (var ran at load 30) |

A later set of four more pairs, run while load rose to 125, gave var/py ratios of 0.78 to 1.83, centered near 1.0 (`quiet_ab.txt`). **Output text:** var matched Python on **83/83** cases in every run, and also matched the cleanup report's original Python run, so the 0/83 meaning-change result carries over unchanged. xcf matched on 81/83. The two differences were formatting only: trailing periods in a list, and "3" vs "three" plus a dropped paragraph break. Both still pass the automatic scorer. [H]

The cleanup report's absolute 85 ms (8 threads) and 132 ms (4 threads) p50 were measured at load average 9 to 10. Today's Python numbers were 192 to 271 ms because the machine was busier. I could not get a quiet window to re-measure absolute values. The defensible statement is **"Swift with a proper build = Python, paired"**, so the cleanup report's latencies hold for Swift as far as this test can show. [H for parity, L for the absolute quiet-machine number]

### 6.3 Why the official XCFramework is slow [H]

Disassembly of the hot kernels (`xcrun objdump --disassemble-symbols`):

| Kernel | official XCFramework (arm64 slice) | source `apple_m1` variant | source `apple_m4` variant |
|---|---|---|---|
| `ggml_vec_dot_q4_K_q8_K` | 0 `sdot` | 16 `sdot` | 16 `sdot` + 8 `smmla` |
| `ggml_gemv_q4_K_8x4_q8_K` | 0 `sdot` | 32 `sdot` | 32 `sdot` |
| `ggml_gemm_q4_K_8x4_q8_K` | 0 `sdot` | 128 `sdot` | 128 `sdot` |
| `ggml_vec_dot_q6_K_q8_K` | 0 `sdot` | 16 `sdot` | 16 `sdot` + 16 `smmla` |

The release script `build-xcframework.sh` (b12887) passes `-DGGML_NATIVE=OFF`, no `GGML_CPU_ARM_ARCH` and `GGML_BLAS_DEFAULT=ON`. It builds a universal `arm64;x86_64` slice with the CMake Xcode generator. The resulting arm64 kernels take the generic, non-dot-product paths, even though `llama_print_system_info()` still reports `DOTPROD = 1`. Restricting the model to the CPU device (`devices = [CPU]`) did not help: still 2.0 to 3.2 s. On M1, which lacks i8mm, use the dotprod variant. On M2 to M4, i8mm and SME are available. All three variants are built by `GGML_CPU_ALL_VARIANTS` and selected at runtime ([ggml CMakeLists, apple_m1 / apple_m2_m3 / apple_m4](https://github.com/ggml-org/llama.cpp/blob/b12887/ggml/src/CMakeLists.txt)).

### 6.4 llama.cpp touches the GPU even when it runs on the CPU [H]

With the Metal backend compiled in, the first backend use logs `ggml_metal_device_init`, compiles 36 embedded Metal libraries (66 ms) and creates a residency set with `keep_alive = 180 s`. This happened with `n_gpu_layers=0`, in both the Python and Swift builds. For a cleanup engine that must stay off the GPU, build llama.cpp with **`GGML_METAL=OFF`**. Alternatively, with `GGML_BACKEND_DL`, ship and load only the CPU variant bundles. In my BACKEND_DL runs that loaded only `libggml-cpu-*.so`, no Metal device was created.

### 6.5 Packaging implication

`GGML_BACKEND_DL` produces separate Mach-O bundles (`libggml-cpu-apple_*.so`, `MH_BUNDLE`) plus `libggml`, `libggml-base` and `libllama` dylibs, all loaded with `dlopen`. Each must live inside the app (for example `Contents/Frameworks/ggml/`) and be signed with Halo's Team ID, or library validation rejects it (section 10.2). They must be loaded with an explicit path, never via the current directory.

## 7. (e) Tool-call parsing parity and Gemma 4 MoE

### 7.1 `ToolCallProcessor` (mlx-swift-lm 3.33.0) vs mlx-lm 0.32.2 parsers [H]

Method:
- Inputs: all 1,511 model outputs from the eval's S2 runs, across 6 models and 4 modes (`results/s2_*.jsonl`).
- Python side: each step was re-parsed exactly as `s2_run.parse_calls` did, using mlx-lm's `qwen3_coder` and `gemma4` parsers plus jsonschema validation. This reproduced the recorded attempts for every record (0 mismatches).
- Swift side: the 3.33.0 `Libraries/MLXLMCommon/Tool/**` sources (29 files, 9,215 lines) were compiled with five dependency files and two small shims for `Chat` and `ReasoningBudgetTransition`, so no MLX was needed. Each output was fed to `ToolCallProcessor(format: .qwen35 | .gemma4, tools:)` both in random 1 to 6 character chunks and as whole text, with `.permissive` and `.strict` validation.

| Format, mode | Steps | Python valid / attempts | Swift `.strict` accepted | Same accepted calls as Python |
|---|---|---|---|---|
| Qwen (qwen35), free | 256 | 136 / 136 | 136 | 256 / 256 |
| Qwen, wide (22 tools) | 254 | 133 / 133 | 133 | 254 / 254 |
| Qwen, constrained | 259 | 138 / 140 | 138 (2 rejected as `incomplete_output`) | 259 / 259 |
| Qwen, constrained ws=1 | 186 | 97 / 97 | 97 | 186 / 186 |
| Gemma 4, free | 132 | 72 / 73 | 72 (1 `invalid_arguments`) | 132 / 132 |
| Gemma 4, wide | 140 | 75 / 83 | 75 | 140 / 140 (one garbled `call<audio\|>...` fragment that Python counts as a failed attempt; Swift treats it as text) |
| Gemma 4, constrained | 142 | 70 / 91 | **82** | 130 / 142 (all 12 differences: Swift accepts `{\n key:`) |
| Gemma 4, constrained ws=1 | 142 | 70 / 90 | **90** | 122 / 142 (all 20 differences: same cause) |

Per model, on the same recorded text, the valid-call rate under constraints would be:
- Gemma 4 12B: 82% to 94% (constrained), 83% to 100% (ws=1).
- Gemma 4 26B-A4B: 71% to 86% (constrained), 71% to 100% (ws=1).

The eval's "XGrammar broke Gemma 4" finding was largely a Python-parser artifact. The remaining reasons to keep constraints off (no accuracy gain, the empty thought channel, runaway whitespace) still stand. Streaming and whole-text parsing gave identical calls on all 1,511 steps.

Caveats:
- This is **parse parity on identical text**. It does not show that Swift *generates* the same tokens. The eval showed decode and TTFT parity for dense models on 3.31.4, but not token equality.
- Swift's default `ToolCallValidationPolicy` is `.permissive` (schema-invalid arguments are forwarded). Halo should construct processors with `.strict`, or validate itself, as the Python harness did.

### 7.2 Gemma 4 26B-A4B (MoE) loading in 3.33.0 [M]

- 3.33.0 has an MoE router, experts and `SwitchGLU` in `Gemma4Text.swift` (`enable_moe_block`, `num_experts`, `top_k_experts`).
- Setup: `mlx-community/gemma-4-26b-a4b-it-4bit` at the eval's revision `0d77464e`. I used the real `config.json` and the real safetensors headers fetched with HTTP range requests, then built sparse shards (15.3 GB apparent, 416 KB on disk). I ran mlx-swift-lm's own load sequence: `prepareCheckpoint` (sanitize), per-layer `quantize` from `config.quantization` (group 64, 4-bit), then `update(parameters:verify: .all)`.
- Result: 1,697 checkpoint tensors became 1,339 after sanitize (vision and audio towers dropped). **`update(verify: .all)` accepted every key and shape**, including 270 expert and 150 router tensors. Peak footprint was 17.5 MB, because MLX arrays are lazy and no weight was read.
- Not tested: numerical correctness and decode speed with real weights. The MoE decode gap of 11 to 18% on 3.31.4 (Qwen3.6) needs re-measuring on 3.33.0 with real weights.

## 8. (f) EmbeddingGemma 2 through MLXEmbedders 3.33.0 [M]

Model: `mlx-community/embeddinggemma-2-bf16` revision `1a4ffddb`, `model.safetensors` SHA-256 `ffaf2604...459c` (matches the HF LFS oid), `model_type: embedding_gemma2`. Inputs were chunks from the eval's meeting transcripts, with the model card's task prefixes. `Memory.cacheLimit` was 256 MB. Two runs; other processes used 44 to 50 GPU-seconds during each ~55 s run (measured with `ioreg` `AGXDeviceUserClient`).

| Workload | Run 1 | Run 2 |
|---|---|---|
| Load (`EmbedderModelFactory.loadContainer`) | 576 ms | similar |
| Query, batch 1, ~16 tokens | p50 45.3 ms, p95 65.4 ms | p50 49.8 ms, p95 67.2 ms |
| 100-word chunks (~151 tokens), batch 1 | 10.6 docs/s (1,604 tok/s) | 10.5 docs/s |
| 100-word chunks, batch 16 | **38.5 docs/s (5,821 tok/s)** | 28.8 docs/s (4,347 tok/s) |
| 100-word chunks, batch 64 | 35.6 docs/s | 28.2 docs/s |
| 400-word chunks (~580 tokens), batch 16 | 8.0 docs/s (4,617 tok/s) | 6.8 docs/s |
| MLX peak / active after run | 2,340 MB / 517 MB | same |

Output: 768-d, L2 norm 1.000. Retrieval quality was not evaluated here; report 06's M6 and M7 still apply.

Planning numbers: re-embedding a 1-hour meeting (about 11k words, so about 110 chunks of 100 words) takes about 3 to 4 s at batch 16 on a contended M4 Max. A query embedding costs about 50 ms, which is within the agent's retrieval budget. Base chips will be several times slower; not measured.

## 9. (g) `swift test` with MLX under Swift 6.4 [H]

A Swift Testing test (`MLXArray([1,2,3]) + 1`, `eval`, `#expect == [2,3,4]`) in the full-graph package: `swift test` built in 187 s and **passed in 0.652 s** on `Device(gpu, 0)`. MLX core `36969c09` contains mlx PR #4527 ("Fix default.metallib lookup under swift test with Swift Build", merged 2026-10-05, 48 commits before the pinned submodule). mlx-swift issue #460 is still marked open, but it did not reproduce. Caveat: this was the open-source 6.4.2 toolchain with the macOS 26.0 SDK, not Xcode 27.2. Report 08's rule "MLX tests only via xcodebuild" can be relaxed to "`swift test` works on Swift 6.4+; keep one xcodebuild test job for the app layout".

## 10. (h) Signing, entitlements and notarization

### 10.1 Pre-notarization lint of the built layout (Xcode 26.0.1 Release, ad-hoc) [H]

| Mach-O | Archs | minos / SDK | Hardened runtime | Signer | Timestamp | get-task-allow |
|---|---|---|---|---|---|---|
| `Contents/MacOS/HaloInt` | arm64 | 26.0 / 26.0 | yes | ad-hoc | no | **yes** |
| `XPCServices/HaloSpeech.xpc/.../HaloSpeech` | arm64 | 26.0 / 26.0 | yes | ad-hoc | no | **yes** |
| `XPCServices/HaloLLM.xpc/.../HaloLLM` | arm64 | 26.0 / 26.0 | yes | ad-hoc | no | **yes** |
| `Sparkle.framework/Versions/B/Sparkle` | x86_64, arm64 | 12.0 / 26.5 | yes | ad-hoc | no | no |
| `Sparkle.framework/.../Autoupdate`, `Updater.app`, `Installer.xpc`, `Downloader.xpc` | x86_64, arm64 | 12.0 / 26.5 | yes | **ad-hoc (as shipped)** | no | no |
| `llama.framework/Versions/A/llama` | x86_64, arm64 | 13.3 / 26.4 | yes | ad-hoc (re-signed by Xcode) | no | no |
| `SQLCipher.framework/Versions/A/SQLCipher` | x86_64, arm64 | 11.0 / 15.5 | yes | ad-hoc (Zetetic's Developer ID replaced by Xcode) | no | no |

`codesign --verify --deep --strict` passed. NemoTextProcessing and MLX are static, so they have no separate signature; metallibs are resources, not code. The items a Developer ID **Archive + Export** must fix are the expected ones: Developer ID signature, secure timestamp, and stripping `get-task-allow`, which Xcode adds to "Sign to Run Locally" builds. Sparkle's docs say Xcode's Archive/Export for notarization re-signs Sparkle's XPC services and helpers, keeps the hardened runtime and strips `get-task-allow`. "Code Sign On Copy" alone re-signs only the framework, which matches what I saw ([Sparkle: Sandboxing / code signing](https://sparkle-project.org/documentation/sandboxing/)). Never sign with `--deep`: Downloader.xpc keeps its own entitlements (`--preserve-metadata=entitlements` since Sparkle 2.6). `syspolicy_check notary-submission` correctly rejected the ad-hoc app. It and `syspolicy_check distribution` are the local gates to run in CI before and after `notarytool`. [H for the lint, M for the parts that need Developer ID]

### 10.2 Library validation breaks ad-hoc local runs [H]

Launching the ad-hoc, hardened-runtime app failed in dyld:

> `Library not loaded: @rpath/SQLCipher.framework/Versions/A/SQLCipher ... code signature ... not valid for use in process: mapping process and mapped file (non-platform) have different Team IDs`

This happened although Xcode had re-signed the framework ad-hoc (`--sign - -o runtime --preserve-metadata=identifier,entitlements,flags`). An ad-hoc process has no Team ID, so library validation rejects every non-system library. Re-signing the app with `com.apple.security.cs.disable-library-validation` made everything work: SQLCipher, llama, Sparkle, MCP and both XPC services. Consequences:

- Developer and CI test builds of the real layout must be signed with a team identity: Apple Development locally, Developer ID for release. Alternatively, add `disable-library-validation` **only** in a Debug entitlements file, guarded by a CI check that the Release entitlements lack it.
- The same applies to llama.cpp `GGML_BACKEND_DL` bundles, which are loaded with `dlopen`.

### 10.3 Entitlements and profiles for the XPC services [M]

TN3125 defines "app" to include "XPC Services" for provisioning-profile purposes ([TN3125](https://developer.apple.com/documentation/technotes/tn3125-inside-code-signing-provisioning-profiles)). Each XPC service that claims a restricted entitlement therefore needs its own App ID and its own `Contents/embedded.provisionprofile`. On macOS, `com.apple.security.application-groups` is unrestricted (TN3125). But the data-protection report's `group.`-prefixed group and the keychain access group need profile authorization (Quinn, [forum 721701](https://developer.apple.com/forums/thread/721701), rev. 2025-08-12). Simplest correct design:
- Keep the app group, the keychain access group and the profile on **Halo.app only**.
- Have the app open files in the group container and pass file descriptors, data or already-decrypted content over XPC.
- Give the XPC services no restricted entitlements.

If a service must open the group container itself, register `<bundle-id>.HaloSpeech` and `.HaloLLM` App IDs with the App Groups capability and embed a Developer ID profile in each. This needs a test with real credentials (open question 1).

## 11. Effect on the open conflicts

- **Toolchain and minimum OS:** strengthened. Xcode 26.0.1 is now blocked three ways (section 3.3), and the trait problem silently removes features instead of failing the build. Swift 6.4.2, the Xcode 27.2 compiler, built and tested the full graph. **Adopt Xcode 27.2 before writing app code.** The deployment target is a separate decision: everything here ran with `macOS 26.0` as the deployment target.
- **Cleanup engine and process (unresolved):**
  - The engine is settled. llama.cpp is a v1 dependency, but **not the official XCFramework**: use a pinned source build, CPU-only (`GGML_METAL=OFF`), with Apple CPU variants.
  - Do not host it in `HaloLLM.xpc`. That service is meant to be killed to reclaim GPU memory, and cleanup is on the dictation hot path.
  - Hosting choice: either `HaloSpeech.xpc` (already resident, already on the hot path, keeps C++ ML code out of the UI process; costs about 0.5 GB resident) or the app process.
  - I lean to `HaloSpeech.xpc` [M]: the XPC round trip is 0.1 ms (gap-runtime-process-topology), and a llama crash would then not take the UI down. This is a decision for the owner, not a measured necessity.
- **Signing (08 vs data protection):** the data-protection report's embedded profile and entitlements are needed. Add two rules: local and CI test builds need a team identity (section 10.2), and the XPC services should not claim restricted entitlements (section 10.3).
- **Structural tags (06 vs eval):** the eval's Gemma 4 failure under tags came mostly from the Python parser. Swift's `.gemma4` parser accepts those calls (section 7.1). The eval's recommendation (constraints off by default) still holds for other reasons.
- **Repo hygiene:** section 14 gives the lines this report adds to CLAUDE.md and README, and the earlier lines they replace.

## 12. Recommendations

1. Upgrade to macOS 26.7.3 (or 27.x) plus **Xcode 27.2** and the Metal Toolchain. Pin `swift-tools-version: 6.2` or later in Halo's own packages, and commit `Package.resolved`. [H]
2. Put all third-party dependencies in **local Swift packages** (`HaloKit`, `HaloSpeechKit`, `HaloLLMKit`), so traits are declared in a manifest Xcode reads (for example FluidAudio `traits: ["NemoTextProcessing", "Diarizer"]`, which also drops TTS). Add a test and a startup self-check for `TextNormalizer.shared.isNativeAvailable == true` and for the Diarizer APIs. [H problem, M fix]
3. Build llama.cpp from the pinned b-tag yourself. Use `GGML_METAL=OFF` for the cleanup engine and `GGML_BACKEND_DL=ON GGML_CPU_ALL_VARIANTS=ON`. Load the variant bundles from `Contents/Frameworks/ggml/` by explicit path, and sign them with Halo's Team ID. Record the b-tag, commit and SHA-256 of the built products. Add a CI benchmark that fails if s1-mini p50 rises more than 1.5x above a paired reference. Do not use the release XCFramework for CPU inference. [H]
4. Keep MLX only in `HaloLLM.xpc`. Set `GPU.metallib` explicitly at service start, and self-test one GPU op. [H/M]
5. SQLCipher guard in CI: `nm -m` on every Halo Mach-O must show `_sqlite3_*` `(from SQLCipher)`; no target may link `sqlite3`; the runtime and tests check `cipher_version` and the file header. [H]
6. Construct `ToolCallProcessor` with `ToolCallPolicy(validation: .strict)`. Add a regression test that replays the recorded S2 outputs (this report's `steps.json`) through Swift and compares the accepted calls with the stored Python results. [H]
7. Re-measure on the upgraded machine, with the same harnesses, when it is quiet:
   - s1-mini latency (expect parity with Python).
   - Gemma 4 26B-A4B real-weight decode and S2.
   - EmbeddingGemma 2 throughput.
   - Notarization of an Archive/Export with a real Developer ID, including Sparkle's helpers and the ggml bundles. [M]
8. Treat the effective toolchain floor as moving. Run a weekly CI job that resolves the newest allowed dependency versions on the pinned Xcode. swift-log 1.17 is the current example. [H]

## 13. Open questions (need the upgraded machine or credentials)

1. Notarization end to end: `xcodebuild archive`, `-exportArchive` with `method = developer-id`, `notarytool submit --wait`, `stapler staple`, `syspolicy_check distribution`. Cover the embedded profile, the app group and keychain groups, Sparkle's helpers and the ggml `.so` bundles. Does an XPC service without the app-group entitlement get a prompt or a denial on macOS 27 when it touches the group container?
2. Does **Xcode 27.2** apply FluidAudio's default traits (and `traits:` overrides in a local package manifest) for an app target? (Xcode 26.0.1: no; 26.4: partial per forum.)
3. mlx-swift 0.33 inside `HaloLLM.xpc` built by Xcode 27.2: confirm the metallib path and a real model load (only 0.31.4 was tested in Xcode).
4. Gemma 4 26B-A4B with real weights in 3.33.0: output sanity, S2 replay with generation, and the MoE decode gap vs Python.
5. Quiet-machine absolute numbers for s1-mini (Swift, source build) on M4 Max and on a base M1/M2. Is the M1 dotprod-only variant within the 300 ms budget?
6. EmbeddingGemma 2 on an idle GPU, and its interaction with an active LLM decode.
7. Why SwiftPM's artifact download stalls in this sandbox. Probably environmental, but CI should exercise the real `url:`/`checksum:` path once.

## 14. Lines to mirror into CLAUDE.md / README (supersede older text)

CLAUDE.md (build and integration gotchas):
```
- Toolchain: Xcode 27.2 (Swift 6.4.x). Xcode 26.0.x cannot build Halo: mlx-swift needs tools 6.3, swift-log >= 1.17 needs Swift 6.2.3, and Xcode 26.0 ignores package traits (FluidAudio ITN/diarization silently compiled out). Source: docs/research/gap-swift-stack-parity-integration.md
- FluidAudio traits are declared in our local package manifest; tests assert TextNormalizer.shared.isNativeAvailable and that Diarizer APIs exist.
- llama.cpp: build from the pinned b-tag (GGML_METAL=OFF, GGML_BACKEND_DL=ON, GGML_CPU_ALL_VARIANTS=ON). Never use the release llama.xcframework for CPU inference: its arm64 kernels lack dot-product code (6-10x slower, measured).
- SQLCipher: no target may link sqlite3. CI checks `nm -m` shows _sqlite3_* "(from SQLCipher)" and that halo.db does not start with "SQLite format 3".
- MLX lives only in HaloLLM.xpc; set GPU.metallib explicitly at service start. `swift test` with MLX works on Swift 6.4+.
- Tool calls: ToolCallProcessor(..., toolCallPolicy: .init(validation: .strict)).
- Signing: local/CI layout builds need a team identity (ad-hoc + hardened runtime fails library validation on embedded frameworks). Never sign with --deep. Notarize via Archive/Export (re-signs Sparkle helpers). Restricted entitlements only on Halo.app.
```
These replace: 08's "MLX tests only via xcodebuild" rule (now: `swift test` works on 6.4+), and any line implying the llama.cpp XCFramework is fine for the cleanup path. They complement, not repeat, the data-protection and cleanup lines.

README (developer setup): "Requires Xcode 27.2 and the Metal Toolchain (`xcodebuild -downloadComponent MetalToolchain`). Dependencies are pinned in `Package.resolved`; llama.cpp is built by `make llama` from a pinned tag."

## 15. Reproduce

All under `/private/tmp/claude-501/-Users-cameronkeith--paradev-projects-notwsprflow/a7855bd6-8353-4468-90d0-3370ca59e796/scratchpad/bench/gap-swift-stack-parity-integration/` (scratch may be cleared):
- `fullgraph/`: the full-graph package (`Package.swift`, `Package.resolved`, `.swiftpm/configuration/mirrors.json`), `Sources/fullgraph` (all-module smoke), `Sources/gemma4check` (MoE structural load), `Sources/eg2bench` (EmbeddingGemma 2), `Tests/MLXProbeTests` (`swift test`). Build with `toolchain/exp/swift-6.4.2-RELEASE-osx-package.pkg/Payload/usr/bin/swift build -c release --cache-path spmcache642`. The toolchain came from `https://download.swift.org/swift-6.4.2-release/xcode/swift-6.4.2-RELEASE/swift-6.4.2-RELEASE-osx.pkg` via `pkgutil --expand-full`.
- `xpclayout/`: XcodeGen 2.49.0 spec (`project.yml`) for `HaloInt.app` + `HaloSpeech.xpc` + `HaloLLM.xpc`, sources in `App/`, `HaloSpeech/`, `HaloLLM/`, `Shared/`; `prenotary_lint.sh`; build with `xcodebuild -project HaloInt.xcodeproj -scheme HaloInt -configuration Release -derivedDataPath dd -clonedSourcePackagesDirPath sp build`.
- `sqlcoexist/` (SwiftPM coexistence test; `WITH_SYS_SQLITE=1 SYS_FIRST=0|1`), `linkorder/t.c` (link-order demo).
- `s1swift/` (`s1bench` Swift harness, `ab.sh`, `devcheck.sh`, `cases_s1.json`), `s1variants/` (harness linked to the source build), `pyref/` (the cleanup report's `run_llama.py`, `common.py`, cases), `repos/llama-src/llama.cpp-b12887/build-variants/bin/` (source build), `venv-llama/` (llama-cpp-python 0.3.38).
- `toolparity/`: `export_steps.py`, `main.swift` + two shims, `compare.py`, `steps.json`, `swift_out.json`.
- `repos/`: GRDB 7.12.1 fork (`grdb-sqlcipher`, the diff is the 8 manifest edits), local mirrors with checksum-verified artifacts (`sqlcipher-local`, `sparkle-local`, `fluidaudio-local`), mlx-swift-lm 3.33.0 source.
- `results/`: `s1/` (all JSON, `ab_summary.txt`, `isolate_variants.txt`, `devices_check.txt`, `quiet_ab.txt`), `prenotary_lint.txt`, `eg2_runs.txt`, `fullgraph_run.txt`. `logs/`: all build logs.
- **Status update (2026-12-01, resumed run):** the whole scratch directory was cleared when the session restarted (about 15:03 local). None of the artifacts listed above survive, so the numbers in this report can be reproduced only by rebuilding from the recipes here. On resume I re-checked these load-bearing facts against primary sources, and all still hold: `build-xcframework.sh` at b12887 passes `-DGGML_NATIVE=OFF` and `GGML_BLAS_DEFAULT=ON`; swift-log 1.17.0 (2026-11-04) uses `nonexhaustive` in `StreamLogHandler.swift`, and 1.16.2 (2026-10-22) is the last release without it; mlx PR #4527 was merged 2026-10-05; FluidAudio v0.18.5, mlx-swift-lm 3.33.0 and mlx-swift 0.33.0 are still the newest releases. llama.cpp has moved on to b12909 (2026-12-01 22:12 UTC). Pin a tag and re-run the kernel disassembly check from section 6.3 whenever the pin changes.
- Disk was at 98% (17 to 21 GB free, other agents deleting files), so after the runs I deleted the rebuildable bulk: the expanded Swift 6.4.2 toolchain, all `.build`/DerivedData/SourcePackages directories, SwiftPM caches and the EmbeddingGemma 2 weights. Sources, scripts, mirrors, results, logs, the s1-mini GGUF and the llama.cpp variant libraries remain. To re-run, re-download the toolchain (URL above) and the model (revision above), then rebuild.

## Sources

Primary sources read or run for this report (dates are release or publish dates):
- swift.org release API and Swift 6.4.2 toolchain (2026-10-29; listed for Xcode 27.2): https://www.swift.org/api/v1/install/releases.json , https://download.swift.org/swift-6.4.2-release/xcode/swift-6.4.2-RELEASE/swift-6.4.2-RELEASE-osx.pkg
- mlx-swift 0.33.0 manifest and releases: https://github.com/ml-explore/mlx-swift/releases ; MLX metallib lookup at `36969c09`: https://github.com/ml-explore/mlx/blob/36969c094354086e15d2a327a9c50feb20b9cf11/mlx/backend/metal/device.cpp ; `current_binary_dir`: https://github.com/ml-explore/mlx/blob/36969c094354086e15d2a327a9c50feb20b9cf11/mlx/backend/common/utils.cpp ; mlx PR #4527 (merged 2026-10-05): https://github.com/ml-explore/mlx/pull/4527 ; mlx-swift issue #460 (open): https://github.com/ml-explore/mlx-swift/issues/460
- mlx-swift-lm 3.33.0 (2026-11-17) source: `Libraries/MLXLMCommon/Tool/*`, `Load.swift`, `LanguageModel.swift`, `Libraries/MLXLLM/Models/Gemma4*.swift`, `Libraries/MLXEmbedders/*`: https://github.com/ml-explore/mlx-swift-lm/tree/3.33.0 ; unsafe-flags issue #518: https://github.com/ml-explore/mlx-swift-lm/issues/518
- FluidAudio v0.18.5 (2026-11-29), `Package@swift-6.2.swift`, `ITN/TextNormalizer.swift`: https://github.com/FluidInference/FluidAudio/tree/v0.18.5 ; text-processing-rs v0.3.4 (2026-11-13): https://github.com/FluidInference/text-processing-rs/releases/tag/v0.3.4
- MCP swift-sdk 0.12.1 (2026-05-07): https://github.com/modelcontextprotocol/swift-sdk ; swift-log 1.17.0 to 1.17.2 (2026-11-04 to 2026-11-17): https://github.com/apple/swift-log/releases ; SE-0487 (Implemented, Swift 6.2.3): https://github.com/swiftlang/swift-evolution/blob/main/proposals/0487-extensible-enums.md
- swift-huggingface 1.0.1 (2026-11-18): https://github.com/huggingface/swift-huggingface ; swift-transformers 1.4.0 (2026-11-02): https://github.com/huggingface/swift-transformers ; swift-xet: https://github.com/huggingface/swift-xet
- GRDB 7.12.1 (2026-11-30) and its GRDB+SQLCipher manifest comments: https://github.com/groue/GRDB.swift ; SQLCipher.swift 4.20.0 (2026-10-27): https://github.com/sqlcipher/SQLCipher.swift ; SQLite "How To Corrupt", multiple copies of SQLite: https://www.sqlite.org/howtocorrupt.html
- KeyboardShortcuts 3.1.0 (2026-09-11): https://github.com/sindresorhus/KeyboardShortcuts ; Sparkle 2.10.1 (2026-10-25): https://github.com/sparkle-project/Sparkle/releases ; Sparkle signing guidance: https://sparkle-project.org/documentation/sandboxing/
- llama.cpp b12887 (2026-12-01) release assets and digests: https://github.com/ggml-org/llama.cpp/releases/tag/b12887 ; `build-xcframework.sh`, `ggml/src/CMakeLists.txt`, `ggml/src/ggml-cpu/CMakeLists.txt`, `include/llama.h` at b12887: https://github.com/ggml-org/llama.cpp/tree/b12887 ; llama-cpp-python 0.3.38 (PyPI 2026-11-23): https://pypi.org/project/llama-cpp-python/0.3.38/
- Hugging Face model repos: https://huggingface.co/superwhisper/s1-mini-GGUF , https://huggingface.co/mlx-community/gemma-4-26b-a4b-it-4bit (rev 0d77464e), https://huggingface.co/mlx-community/embeddinggemma-2-bf16 (rev 1a4ffddb)
- Apple: Resolving common notarization issues: https://developer.apple.com/documentation/security/resolving-common-notarization-issues ; TN3125 Inside Code Signing: Provisioning Profiles: https://developer.apple.com/documentation/technotes/tn3125-inside-code-signing-provisioning-profiles ; App Groups: macOS vs iOS (Quinn, rev. 2025-08-12): https://developer.apple.com/forums/thread/721701 ; Xcode 26.4 package traits forum report (Mar 2026): https://developer.apple.com/forums/thread/820911
- XcodeGen 2.49.0 (2026-11-25): https://github.com/yonaskolb/XcodeGen/releases
- Earlier Halo reports used as inputs: `docs/research/04`, `05`, `06`, `08`, `gap-cleanup-model-hot-path.md`, `gap-local-data-protection.md`, `gap-local-llm-agent-summary-eval.md`, `gap-runtime-process-topology.md`.
