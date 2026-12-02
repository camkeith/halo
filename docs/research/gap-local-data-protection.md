# Gap research: at-rest protection and threat model for Halo's local data

- **Date:** 2026-11-30
- **Scope:** How Halo should protect what it stores on disk: raw audio, transcripts, dictation history (including text typed into other apps), the GRDB/SQLite context graph and embeddings, agent chat history, `mcp.json`, Hugging Face and MCP tokens, logs and models. The app is a non-sandboxed, hardened-runtime, notarized Developer ID app targeting macOS 26 and 27.
- **Method:** Apple primary sources (macOS 15, 26.x and 27.x release notes pulled as JSON from developer.apple.com; Apple Platform Security guide pages with their published dates; TN3137; WWDC23 and WWDC24 privacy sessions; Apple DTS forum answers), SQLite and Zetetic docs, GitHub source of competitors via `gh`, and six hands-on experiments on the dev machine (Apple M4 Max, macOS 26.1 build 25B78, Xcode 26.0.1). Experiment sources, binaries and raw CSVs are in `/private/tmp/claude-501/-Users-cameronkeith--paradev-projects-notwsprflow/a7855bd6-8353-4468-90d0-3370ca59e796/scratchpad/bench/gap-local-data-protection/`.
- **Confidence labels:** **[H]** verified in a primary source or by experiment; **[M]** one good source or a strong inference; **[L]** secondary source, vendor marketing or untested reasoning.
- **Not done:** I did not build a Team-ID-signed test app, because this machine has no code-signing identity (`security find-identity` reports 0 valid identities). Questions that need a signed app are listed as spikes in section 11.

---

## TL;DR

1. **Any process running as the user can read `~/Library/Application Support/Halo` today.** Apple says so directly: "Data outside of a container can be read by any un-sandboxed process" (WWDC24 session 10123). That includes the stdio MCP servers Halo launches. macOS 14+ app data protection covers only **app containers** (sandboxed apps) and, since macOS 15, **app group containers**. It does not cover plain Application Support folders. [H]
2. **A non-sandboxed Developer ID app can still get that protection by storing data in an app group container.** Apple's Xcode docs say: "In macOS 15 and later, app group containers offer System Integrity Protection for your app's local files even if the app doesn't have the App Sandbox capability." On macOS 15 and 26, other teams' apps get a consent prompt. **On macOS 27 they are denied by default with no prompt**, and (listed as a known issue) a process without a bundle ID (node, python, CLI tools) cannot be granted per-container access at all, only Full Disk Access (FDA). Halo should keep all sensitive data under `~/Library/Group Containers/<group id>/`. [H]
3. **Container protection does not stop apps that already have Full Disk Access** (backup tools, terminals, IDEs and AI coding agents; the process that ran these experiments had FDA). It also probably does not stop Halo's own child processes, because TCC follows the chain from child to parent (Apple DTS, 2025-11). So Halo also needs **encryption at rest with a key the OS keeps from other processes**. [H for FDA, M for children]
4. **Apple's system SQLite cannot do this for third parties.** Its compile options include `CODEC=see-cccrypt` and `HAS_CODEC_RESTRICTED`. In my test, `PRAGMA key` returned SQLITE_OK and **silently wrote a plaintext database**. Never rely on it. [H, experiment]
5. **Use SQLCipher 4.20.0 (2026-10-27, BSD-3-Clause, SQLite 3.54.1) through Zetetic's official `SQLCipher.swift` package**, with GRDB 7.12.1 forked per the "GRDB+SQLCipher" comments in GRDB's own `Package.swift` (GRDB has no SwiftPM switch). The official binary has FTS5, SNAPSHOT (needed by GRDB `DatabasePool`), PREUPDATE_HOOK, SESSION and `TEMP_STORE=2` (temp tables in memory). It also allows extension loading, which unblocks sqlite-vec (blocked on system SQLite, report 06). [H]
6. **Measured cost on this M4 Max** (50k chunks plus 768-d Float16 embeddings, 208 MB DB, FTS5 bm25): with an 8 MB page cache, SQLCipher's defaults make FTS queries about **3x slower** (1.3 ms to 4.0 ms p50), point reads 2.3x and a full embedding scan 4.4x (57 ms to 248 ms). Single-row commits go from 48 to 96 µs. **With a 256 MB page cache the read overhead drops to +7 to +13%**, which matches Zetetic's "5-15%". HMAC-SHA512 page authentication is most of the cost. All numbers stay small next to LLM latency. [H, experiment; machine was under load, see section 4.3]
7. **Store the 256-bit DB key in the data protection keychain** (`kSecUseDataProtectionKeychain`, `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`), and pass it as a raw key so there is no PBKDF2 step (102 ms per connection open in my test). Data protection keychain items are scoped by signed entitlements, so other processes cannot read them. **This needs an embedded Developer ID provisioning profile** (TN3137), which report 08 does not plan for. Because the key is ThisDeviceOnly, Halo also needs a **user-held recovery key**, or a Time Machine restore to a new Mac yields an unreadable library. [H for mechanism, M for migration behavior]
8. **On Apple silicon, files are protected by a volume key, not per-file keys, unless the app opts into a higher class** (Apple Platform Security, 2026-08-03). I verified that a non-sandboxed binary can set `FileProtectionType.complete` on macOS 26.1, and that files created in such a directory inherit it, including SQLite's db and -wal (but not -shm). Use Class A on the audio directory for per-file keys. It does **not** protect against same-user processes while the user is logged in. [H for API behavior, M for the per-file key claim, which comes from Apple's guide]
9. **Deleting a file does not reliably erase audio on APFS.** Time Machine local snapshots capture the whole volume hourly, ignore backup exclusions and live for 24 hours. External Time Machine backups keep deleted files much longer. Secure overwrite is gone on flash (Apple removed Secure Empty Trash in OS X 10.11, and `srm` no longer ships). The only reliable mechanism is **crypto-shredding**: encrypt each recording with its own key and destroy the key at retention expiry. Exclude raw audio from Time Machine. Inside SQLite, turn on `PRAGMA secure_delete` and FTS5 `secure-delete` (SQLite 3.42+), because FTS5 otherwise keeps deleted text in its index. [H]
10. **Side channels must be closed too.** Spotlight indexes `~/Library/Application Support` (31,482 plain-text items on this machine). Embeddings can be inverted back to text (vec2text recovered 92% of 32-token inputs exactly). Process environment variables of non-Apple binaries are readable by other same-user processes (`ps eww`; verified with an ad-hoc-signed binary, and `node` or `python` MCP servers carrying `env` secrets from `mcp.json` are in the same position). Foundation `Process` closes inherited descriptors but raw `posix_spawn` leaks every descriptor without `FD_CLOEXEC`, and report 06 recommends raw `posix_spawn` for process groups. `swift-huggingface`'s `.environment` token provider reads plaintext token files. [H, experiments and sources]
11. **Competitors:** Wispr Flow kept a 694 MB plaintext `flow.sqlite` with mode `-rw-r--r--`, holding audio BLOBs, `textboxContents`, AX text and a screenshot column (forensic write-up, 2026-04). VoiceInk, Muesli and anarlog all keep plaintext SQLite in Application Support; anarlog states local data relies on "FileVault, BitLocker". Granola keeps dictation audio encrypted on disk and deletes it after 24 h by default. A secondary source says Granola encrypted its local notes cache in 2026. **No local-first competitor encrypts its local database.** "Encrypted on your Mac, readable only by Halo" is an honest, checkable differentiator. [H for code and docs, L for the Granola cache claim]
12. **Halo's own surfaces are now the weakest link.** Once the files are protected, a same-user attacker will go through Halo instead: a local MCP server or CLI, App Intents, URL schemes, export folders, the clipboard, or prompt injection that makes the agent send graph content to an MCP tool. At-rest controls do not touch these. They belong in the agent policy (report 06) and must be authenticated.

---

## 1. What Halo stores, and how sensitive it is

| # | Asset | Where it comes from | Sensitivity | Notes |
|---|---|---|---|---|
| A1 | Raw meeting audio (mic and system tracks) | Core Audio taps (report 03) | Very high. It holds other people's voices, about 29 MB/h/track as AAC or 691 MB/h/track as float32 (report 03) | Consent and recording laws apply; the voices are third-party data |
| A2 | Dictation audio | Hotkey capture | High | Only needed for retry and re-transcription |
| A3 | Transcripts, notes, summaries, action items | ASR plus LLM | High | The main user value; must survive backups |
| A4 | Dictation history, including text inserted into other apps | Dictation pipeline | Very high: emails, chats, sometimes credentials typed by voice | Wispr stores `textboxContents` and AX text (section 8) |
| A5 | Context graph: entities, facts, chunks, FTS5 index, embeddings | Report 06 schema | Very high. It aggregates A3 and A4, and embeddings are nearly as revealing as text (section 7.4) | One SQLite file (report 06 §B5) |
| A6 | Agent chats, tool calls and MCP tool results | Agent | High. It includes data pulled from third-party systems | |
| A7 | Voiceprints (opt-in, report 03) | Diarization | Biometric (BIPA risk, report 03) | Per-person delete |
| A8 | Secrets: HF tokens, MCP OAuth tokens and API keys | User | High (account takeover) | Report 06 already puts them in the Keychain |
| A9 | `mcp.json` and Halo MCP policy | User | **Integrity-critical.** A malicious edit means code execution at the next launch | Confidentiality is low, integrity is high |
| A10 | Models (GBs) | Hugging Face | Public weights; integrity matters (reports 05, 08) | User LoRA adapters trained on personal data would be sensitive |
| A11 | Logs, crash reports, diagnostics exports | OSLog, MetricKit | Leaks content if strings are logged as public | |
| A12 | Temp files and caches (audio staging, KV or prompt caches, exports) | Many | Often forgotten; plaintext by default | |

---

## 2. Threat model

| Adversary | Capability | Status quo (plain Application Support plus FileVault) | With the proposed design |
|---|---|---|---|
| **T1. Thief with a powered-off or locked Mac** | Physical access, no password | Protected **if FileVault is on**. Apple silicon always encrypts internal storage, but with FileVault off the volume key is "protected only by the hardware UID" ([Apple, 2026-01-28](https://support.apple.com/guide/security/volume-encryption-with-filevault-sec4c6dc1b6e/web)). FileVault is on by default for new setups on macOS 26.4+ ([Apple deployment guide, 2026-09-17](https://support.apple.com/guide/deployment/dep0a2cb7686/web)). **[H]** | Same, plus Halo checks FileVault status at onboarding and warns if it is off |
| **T2. Another local user account (non-admin)** | Own login | `~/Library` is `drwx------` (verified), so blocked. **[H]** | Same |
| **T3. Same-user process with no TCC grants** (a malicious npm postinstall, a compromised helper, a curious app) | Runs as the user | **Can read everything** in Application Support (WWDC24). Can also run `mdfind` over Spotlight's index. **[H]** | Blocked by the group container (prompt on 15/26, deny on 27). If it gets access anyway, it sees only ciphertext. Spotlight excluded. **[H, M for 27 field behavior]** |
| **T4. Same-user process with Full Disk Access** (backup tools, terminals, IDEs, AI coding agents, MDM agents) | FDA bypasses container protection ([WWDC23](https://developer.apple.com/videos/play/wwdc2023/10053/)) | Reads everything | Reads ciphertext only. The key lives in the data protection keychain, which uses entitlement-scoped access groups, not FDA. **[H]** |
| **T5. Stdio MCP servers Halo launches** | Child of Halo; probably inherits Halo's TCC responsibility (mic, Accessibility, Screen Recording, Input Monitoring) | Reads everything; inherits Halo's descriptors if spawned carelessly; reads secrets passed in env | Seatbelt deny-profile on Halo's paths (verified to work on 26.1), `POSIX_SPAWN_CLOEXEC_DEFAULT`, scrubbed env, optional responsibility disclaim (spike). Ciphertext even if a path slips through. **The agent-to-tool exfiltration channel stays open and is report 06's problem.** **[H/M]** |
| **T6. Backups and sync** | Time Machine disks (encryption optional), local APFS snapshots, iCloud | Audio and DB in every backup; deleted data persists | Audio excluded from Time Machine (sticky xattr, verified). The DB is backed up only as SQLCipher ciphertext. The key is ThisDeviceOnly plus a recovery key. Snapshots remain a 24 h window. **[H]** |
| **T7. OS side channels** | Spotlight index, QuickLook, clipboard history and managers, unified log, temp dirs | Leaks | `.noindex`, no plaintext files, concealed pasteboard types (report 07), `privacy: .private` logging, no plaintext temp files **[M]** |
| **T8. Forensic recovery after deletion** | Raw blocks, snapshots, backups | Deleted audio recoverable while snapshots or backups exist | Crypto-shredding per recording **[M]** |
| **T9. Root, kernel or SIP-disabled attacker; live memory** | Everything | Out of scope | Out of scope. The hardened runtime without `get-task-allow` blocks same-user debugger attach ([Apple notarization docs](https://developer.apple.com/documentation/security/resolving-common-notarization-issues)). **[H]** |
| **T10. Halo's own IPC and export surfaces** | Anything that can talk to Halo | n/a | Every surface (local MCP server, CLI, App Intents, URL scheme, localhost) must be authenticated and policy-checked; see section 9.8 **[M]** |

Out of scope: malware already granted Accessibility, Screen Recording or Input Monitoring. It can read Halo's UI or keystrokes regardless of storage. (macOS 27.3 beta 2 narrows two of the broadest grants, Device Control and Data Access and Full Disk Access, with per-app or per-folder choices and an "ask every time" option.)

---

## 3. Who can read `~/Library/Application Support/Halo`?

### 3.1 Short answer

**Every process running as the user, unless it is itself sandboxed.** That includes Terminal, any Homebrew binary, and every stdio MCP server Halo launches. Apple, WWDC24 "What's new in privacy" (June 2024): "Data outside of a container can be read by any un-sandboxed process, and your app may store personal data that your users trust your app with, but do not want to share with anyone else." [H] ([video](https://developer.apple.com/videos/play/wwdc2024/10123/))

WWDC23 (June 2023) introduced app data protection for **app containers**. It told developers whose data lives elsewhere to "adopt App Sandbox in order to extend this new protection to data of your users." [H] ([video](https://developer.apple.com/videos/play/wwdc2023/10053/)) Halo cannot adopt App Sandbox: stdio MCP servers inherit the sandbox (report 06), and dictation needs Accessibility and event taps (reports 07, 08).

### 3.2 What macOS protects, by version

| macOS | Protected locations relevant to Halo | Behavior when another team's process accesses them | Source |
|---|---|---|---|
| 13 | App bundles ("App bundle protection" in Quinn's MAC list; the App Management privilege) | Other apps need the App Management privilege to modify an app bundle | [Quinn, "On File System Permissions" (rev. 2026-09-18)](https://developer.apple.com/forums/thread/678819) [H] |
| 14 Sonoma | **App data containers** (`~/Library/Containers/<id>`) | Prompt "would like to access data from other apps"; valid while the requesting app runs; same Team ID allowed; FDA apps not prompted; `NSDataAccessSecurityPolicy` can narrow the same-team default | [WWDC23 10053](https://developer.apple.com/videos/play/wwdc2023/10053/) [H] |
| 15 Sequoia | **App group containers** (`~/Library/Group Containers/<id>`) "are now protected by System Integrity Protection", including for apps "that aren't ready to sandbox" | Prompt unless the app is entitled: Mac App Store, Team-ID-prefixed group, or a group authorized by an embedded provisioning profile. App extensions are denied without a prompt. (114586798) | [macOS 15 release notes](https://developer.apple.com/documentation/macos-release-notes/macos-15-release-notes), [Xcode docs: Accessing app group containers](https://developer.apple.com/documentation/xcode/accessing-app-group-containers), [WWDC24 10123](https://developer.apple.com/videos/play/wwdc2024/10123/) [H] |
| 26 Tahoe | No change found in the 26.0 to 26.6 release notes | Same as 15 | release notes pulled 2026-11-30 [M] |
| **27 Golden Gate** | Same containers, plus **XProtect may restrict app data "commonly targeted by malicious software"** created by other teams' apps (178668601). Consistent with this, an Apple DTS engineer called a new silent denial of Chrome and Firefox data under Application Support "an intentional change" implemented by MAC (Sep 2026). | "Accessing files in other developer teams' app data containers and app group containers **no longer prompts** the user for authorization; such accesses are **denied by default** and can be managed by the user in Privacy & Security settings" (161835690). Known issue: "a process without a bundle ID cannot be granted access to specific app data containers or app group containers owned by other developer teams"; Apple's workaround is temporary FDA (184660124). Also "Apps can no longer access the local TCC database directly" (90775556). | [macOS 27 release notes](https://developer.apple.com/documentation/macos-release-notes/macos-27-release-notes), [DevForums 847030](https://developer.apple.com/forums/thread/847030) [H] |
| 27.3 beta 2 | FDA becomes grantable **per folder**; Device Control and Data Access splits into System & App Protection Override plus Accessibility | Users are nudged to grant narrower access | [macOS 27.3 beta 3 release notes](https://developer.apple.com/documentation/macos-release-notes/macos-27_3-release-notes) [H] |

The XProtect rule in 27 is Apple-curated. Its scope is undocumented and Halo cannot opt in. Quinn's evergreen post says MAC-protected locations "are undocumented and can change", and that MAC "applies to all processes, including root". [H] Only the group container is a documented, opt-in mechanism a Developer ID app controls.

### 3.3 Using a group container from a non-sandboxed Developer ID app

Requirements (from [Accessing app group containers](https://developer.apple.com/documentation/xcode/accessing-app-group-containers) and [Quinn's app groups post, rev. 2025-08-12](https://developer.apple.com/forums/thread/721701)) [H]:

- Claim the group in `com.apple.security.application-groups`, and locate it **only** with `FileManager.containerURL(forSecurityApplicationGroupIdentifier:)`.
- On macOS Apple now recommends `group.`-prefixed IDs authorized by a provisioning profile. The `<TeamID>.<name>` form needs no profile but has limits; for example, keychain access groups do not support it. Halo needs a Developer ID provisioning profile anyway for the data protection keychain (section 5), so **use `group.<reverse-dns>.halo` with a profile, and keep `<TeamID>.halo` as the fallback if profile issuance is a problem.**
- Apps that can use group containers include "main executables packaged in bundled structures, app extensions, App Clips, and XPC Services". A bare command-line tool cannot. A future `halo` CLI for agents should therefore call into the app over XPC instead of opening the DB.
- Containers "record the identity of the code that created them" (`.com.apple.containermanagerd.metadata.plist`). A container first created under a different team ID causes stray prompts in development. Test on a clean VM (Quinn, [thread 801461](https://developer.apple.com/forums/thread/801461), Sep 2025). [H]

**Caveats Halo must design around:**

1. **FDA bypasses it** (WWDC23). Developers often grant FDA to terminals and AI agents; the process that ran these experiments had FDA (it could list `~/Library/Application Support/com.apple.TCC`). [H]
2. **Halo's own children.** Apple DTS (Nov 2025): "In general, macOS will follow the chain from child process to parent process to determine process responsibility", and a test showed a child inheriting the parent's Input Monitoring grant ([thread 805245](https://developer.apple.com/forums/thread/805245)). A stdio MCP server started by Halo is therefore probably treated as Halo for TCC. If the container check uses the responsible code, the server **can read Halo's container**. Untested; see spike S1. [M]
3. **Consent fatigue on 15 and 26.** A user can click Allow on "node would like to access data from other apps". The grant lasts only for that process instance. On 27 there is no prompt: it is a deny. [H]

### 3.4 Stdio MCP servers: what they can reach (experiments, macOS 26.1)

| Channel | Result | How to close it |
|---|---|---|
| Files under Application Support | Readable (section 3.1) | Group container plus encryption, plus a Seatbelt profile |
| **Seatbelt deny profile** | `sandbox-exec -p '(version 1)(allow default)(deny file-read* file-write* (subpath ".../HaloData"))'` blocked `cat` with "Operation not permitted", and the restriction **was inherited by a grandchild** started via `sh -c`. **[H, experiment E5]** | Wrap every stdio server with a profile denying Halo's container, the Keychains folder and the audio directory. This is the default-deny base for report 06's optional srt wrapper. Caveat: `sandbox-exec` is deprecated, and Quinn says custom SBPL sandboxes are "not something we support" ([thread 852895](https://developer.apple.com/forums/thread/852895), Oct 2026). Treat it as hardening, not a guarantee. |
| **Inherited file descriptors** | SQLite sets `FD_CLOEXEC` on db, -wal and -shm. `FileHandle(forReadingAtPath:)` and plain `open(2)` do **not**. Foundation `Process` passed **none** of the parent's descriptors to the child. Raw `posix_spawn` without `POSIX_SPAWN_CLOEXEC_DEFAULT` passed **every** non-CLOEXEC descriptor. **[H, experiment E3]** | Report 06 recommends raw `posix_spawn` (for `posix_spawnattr_setpgroup`). It must set `POSIX_SPAWN_CLOEXEC_DEFAULT` and `posix_spawn_file_actions_adddup2` only the three pipe ends. Open sensitive files with `O_CLOEXEC`. |
| **Environment variables** | `ps eww` from a sibling process showed `HALO_PROBE_SECRET=...` for an ad-hoc-signed binary. For Apple platform binaries such as `/bin/sleep` the env was hidden. **[H, experiment E4]** | Treat any secret passed through `mcp.json` `env` as readable by every same-user process for the server's lifetime. Show this in the consent UI. Never pass Halo's own secrets (DB key, HF token) to children. Prefer HTTP servers with a Keychain-held bearer token, or servers that read their own Keychain items. |
| **TCC grants** | Probably inherited from Halo (DTS, above) | Spike S1: `responsibility_spawnattrs_setdisclaim` (private API, used by LLDB, Chromium and Mozilla per [Qt blog, 2022, updated 2024-06-11](https://www.qt.io/blog/the-curious-case-of-the-responsible-process)) makes the child its own responsible process. Then on 27 it cannot be granted per-container access at all. Weigh this against App Review-style risk: Halo is not on the App Store, but private API can break in any OS release. |
| **Spotlight queries** | A sandboxed `(allow default)` child can still query `mds` | Keep Halo data out of the index (section 7.2) |
| **The agent itself** | The agent can put graph content into tool arguments | Report 06's policy: per-tool approvals, egress labels, no auto-approve for tools that send data out |

The MCP spec's security guidance agrees: clients should "execute MCP server commands in a sandboxed environment with minimal default privileges", "launch MCP servers with restricted access to the file system", and "warn that MCP servers run with the same privileges as the client" ([MCP spec 2025-11-25, Security Best Practices](https://modelcontextprotocol.io/specification/2025-11-25/basic/security_best_practices)). [H]

---

## 4. Database encryption options

### 4.1 Apple's system SQLite has a codec, but third parties cannot use it

`PRAGMA compile_options` on `/usr/lib/libsqlite3.dylib` (3.51.0, macOS 26.1) includes `CCCRYPT256`, `CODEC=see-cccrypt`, `HAS_CODEC_RESTRICTED`, `ENABLE_FTS5`, `ENABLE_SNAPSHOT`, `OMIT_LOAD_EXTENSION` and `TEMP_STORE=1`. The SDK's `libsqlite3.tbd` exports `_sqlite3_key`, `_sqlite3_key_v2` and `_sqlite3_rekey`. When I ran `PRAGMA key='testpass'` and then created and filled a table, the call returned **rc=0 with no error**. The file began with `SQLite format 3` and `strings` found the marker text in plaintext. **[H, experiment E1]**

Consequence: a developer who adds `try db.usePassphrase(...)` to stock GRDB, or calls `sqlite3_key` on system SQLite, gets **silent plaintext**. Halo's CI must check this (section 9.9).

### 4.2 Options compared

| Option | License / cost | SwiftPM / GRDB path | What it protects | Verdict |
|---|---|---|---|---|
| **FileVault only** (status quo for anarlog, VoiceInk, Muesli, Wispr) | Free | Nothing to do | T1 only | Necessary, not sufficient |
| **Data Protection Class A** (`FileProtectionType.complete`) | Free | Set on the directory; children inherit it (verified, except -shm) | T1, plus per-file keys for crypto-erase on delete. On Mac the class key is discarded "shortly after the last user is logged out" ([Apple, 2024-12-19](https://support.apple.com/guide/security/data-protection-classes-secb010e978a/web)). **Not** T3, T4 or T5 while logged in. | Use for the audio directory |
| **App group container** | Free; needs entitlement (plus profile for `group.`) | `containerURL(forSecurityApplicationGroupIdentifier:)` | T3; partly T5 | **Use** |
| **SQLCipher Community 4.20.0** (2026-10-27) | BSD-3-Clause; attribution in the app and docs ([LICENSE](https://github.com/sqlcipher/SQLCipher.swift/blob/main/LICENSE.md)) | Official `sqlcipher/SQLCipher.swift` binary xcframework (checksum `1505174f...d747`, matching `Package.swift`) plus **a GRDB fork**: GRDB 7.12.1's `Package.swift` says "To use SQLCipher with the Swift Package Manager, you must fork GRDB". The fork is about eight uncommented lines. The DuckDuckGo GRDB fork is stale (GRDB 6.6, last pushed 2025-03-28). | T3, T4, T5, T6 at the DB level | **Use** |
| SQLCipher 5.0.0-beta.1 (2026-10-22) | Same | Same package (`5.0.0-beta.1` tag) | AES-256-GCM (AEAD), 8 KB pages, in-place `PRAGMA rekey` encrypt and decrypt, "Journal spill behavior is now locked down to prevent plaintext writes". **"NOT COMPATIBLE with SQLCipher 4"** by default. | Benchmark once stable; plan a `sqlcipher_export` migration ([release](https://github.com/sqlcipher/sqlcipher/releases/tag/v5.0.0-beta.1)). The journal-spill fix implies 4.x has a plaintext-spill edge case: verify with `fs_usage` in S2 that 4.20 writes no plaintext temp or journal files under Halo's settings. |
| SQLCipher Commercial or Enterprise | Paid | Same API | Adds "Value Level Encryption", "Encrypted Virtual Tables", performance counters ([README](https://github.com/sqlcipher/SQLCipher.swift)) | Not needed |
| SQLite3 Multiple Ciphers 2.7.1 (2026-11-15, SQLite 3.54.1) | MIT | No Swift package. Needs a GRDB "custom SQLite build". | Same as SQLCipher; several cipher schemes including SQLCipher-compatible ones ([repo](https://github.com/utelle/SQLite3MultipleCiphers)) | Fallback if Zetetic's binary becomes a problem |
| SQLite Encryption Extension (SEE) | "US $2000" perpetual source license; AES-128/256 OFB or CCM ([sqlite.org](https://sqlite.org/com/see.html)) | Custom build | Same | Source cannot ship in a public repo; no reason to pay |
| App-level column encryption (CryptoKit) | Free | Any | Breaks FTS5 (you cannot index ciphertext) unless the index stays plaintext, which defeats the point | Use only for blobs (audio, attachments) |

**Compile options of the official SQLCipher.swift 4.20.0 macOS slice** (from `strings` on the binary) [H]: `HAS_CODEC`, `ENABLE_FTS5`, `ENABLE_FTS3/4`, `ENABLE_SNAPSHOT`, `ENABLE_PREUPDATE_HOOK`, `ENABLE_SESSION`, `ENABLE_RTREE`, `ENABLE_STAT4`, `ENABLE_LOAD_EXTENSION`, `TEMP_STORE=2`, `THREADSAFE=1`, `DEFAULT_CACHE_SIZE=-2000`. GRDB defines `SQLITE_ENABLE_FTS5` and `SQLITE_ENABLE_SNAPSHOT` for itself, so the binary satisfies what GRDB expects. Report 06's FTS5 `trigram` tokenizer is part of FTS5. The binary is a dynamic framework; Xcode re-signs it with Halo's identity on export, as library validation requires.

### 4.3 Benchmark (experiment E2)

**Setup.** C harness `src/bench.c`. Workload: 50,000 "chunks", each with 60 Zipf-distributed words and a 1,536-byte blob (768-d Float16 embedding); an external-content FTS5 table (`porter unicode61`) kept in sync by triggers, as in report 06 §B5; WAL; bulk inserts in 500-row transactions. Then 300 single-row commits (dictation-like), close and reopen, 2,000 two-term `OR` FTS5 queries ranked with `bm25()` and joined back for text (top 20), 200 single common-term queries, 20,000 random point reads of text plus blob, and one full scan of all embeddings (the launch-time vector index load in report 06). Each SQLCipher variant used the same official binary, either without a key or with a raw 256-bit key (`PRAGMA key = "x'...'"`). Medians of 5 interleaved repetitions. **Caveat:** the machine was shared with other agents (load average 10 to 14 on 16 cores), so absolute numbers are noisy; relative comparisons come from interleaved runs.

**8 MB page cache per connection** (median of 5):

| Configuration | Bulk insert rows/s | Single-row commit p50 / p95 (µs) | FTS5 2-term OR bm25 p50 / p95 (ms) | FTS5 common term p50 (ms) | Point read (µs) | Full embedding scan (ms) | DB size (MB) |
|---|---|---|---|---|---|---|---|
| Apple system SQLite 3.51.0 | 18,863 | 45 / 161 | 1.95 / 3.57 | 17.5 | 5.0 | 58 | 208 |
| SQLCipher 4.20.0, no key | 14,143 | 48 / 165 | 1.30 / 2.39 | 12.0 | 2.9 | 57 | 208 |
| **SQLCipher, raw key, defaults** (AES-256-CBC, HMAC-SHA512, 4 KB pages) | 11,802 | 96 / 257 | **3.97 / 7.69** | 41.6 | 6.8 | **248** | 210 |
| + `cipher_hmac_algorithm = HMAC_SHA256` | 12,607 | 89 / 249 | 3.10 / 5.86 | 34.4 | 6.0 | 195 | 210 |
| + `cipher_page_size = 16384` | 14,733 | 197 / 453 | 9.63 / 18.0 | 73.4 | 15.6 | 106 | 124 |
| `cipher_use_hmac = OFF` (measurement only; drops tamper detection) | 15,807 | 71 / 214 | 1.75 / 3.37 | 17.6 | 4.0 | 90 | 210 |

**256 MB page cache** (working set fits; median of 3):

| Configuration | Single-row commit p50 (µs) | FTS5 OR p50 / p95 (ms) | FTS5 common p50 (ms) | Point read (µs) | Embedding scan (ms) |
|---|---|---|---|---|---|
| SQLCipher, no key | 76 | 1.24 / 2.19 | 7.9 | 3.6 | 26 |
| SQLCipher, raw key | 175 | 1.40 / 3.65 | 8.4 | 4.5 | 38 |

**Passphrase instead of raw key:** first access after open took **102 ms** (PBKDF2-HMAC-SHA512, 256,000 iterations) versus about 0.5 ms with a raw key. Every new GRDB `DatabasePool` reader connection pays this. Use raw keys.

**Interpretation for Halo** [H for the numbers, M for the budget mapping]:

- Page HMAC dominates the cost. With HMAC off, FTS is only 1.35x plain; Zetetic says the same: "considerable additional processing overhead whenever pages are read or written" ([performance docs](https://www.zetetic.net/sqlcipher/performance/)). Keep HMAC on, since tamper detection matters for the integrity of `mcp.json` policy rows and for the graph. Use **`HMAC_SHA256`** for about 20% on reads, but set it before the DB is first written and keep it on every open.
- **Page cache size is the main lever.** Once pages are decrypted into SQLite's cache the codec is out of the loop, and the overhead falls to the vendor's 5-15%. Give the agent's reader connection 64 to 128 MB. Keep `maximumReaderCount` low (2 or 3), because each GRDB reader has its own cache. Do not plan on memory-mapped I/O: the official binary is built with `DEFAULT_MMAP_SIZE=0`, and pages must pass through the codec anyway (whether SQLCipher accepts a non-zero `mmap_size` on an encrypted DB is unverified; check in S2). [M]
- Do not use 16 KB cipher pages. They help blob scans but triple FTS latency.
- At report 06 scale (about 6 FTS5 queries plus vectors per retrieval), the cold-cache cost is about +3 to +15 ms per retrieval, which is noise next to LLM prefill. The dictation commit cost (+50 to 100 µs) is invisible. The launch-time embedding load grows from about 60 ms to 250 ms per 50k chunks; run it off the main thread, as planned anyway.
- Apple's 3.51.0 build was *slower* on FTS than SQLCipher's 3.54.1 without a key. Compile options and versions differ, so moving to SQLCipher costs less than "system vs encrypted" suggests.

### 4.4 Deletion inside SQLite

- FTS5 normally adds delete markers. Per the [FTS5 docs](https://www.sqlite.org/fts5.html): "the old full-text index entries remain in the database file until they are eventually removed by merge operations on the full-text index. Anyone with access to the database can use these entries to trivially reconstruct the contents of deleted FTS5 table rows." Enable `INSERT INTO t(t, rank) VALUES('secure-delete', 1)` on every FTS5 table (SQLite 3.42.0+, present in both builds). Rows then become unreadable by FTS5 builds older than 3.42, which is fine. [H]
- To keep deleted content out of the file, also set `PRAGMA secure_delete = ON` ("SQLite overwrites deleted content with zeros"), or run `VACUUM` after bulk purges ([pragma docs](https://www.sqlite.org/pragma.html#pragma_secure_delete)). With SQLCipher, freed pages are ciphertext anyway, so `FAST` is a reasonable middle ground. Checkpoint the WAL (`wal_checkpoint(TRUNCATE)`) after retention purges. [H]

---

## 5. Key management

### 5.1 Recommended key hierarchy

```
Data protection keychain (Halo access group, AfterFirstUnlockThisDeviceOnly, not synchronizable)
 ├─ K_db      256-bit random; SQLCipher raw key for halo.db (graph, transcripts, history, chats)
 ├─ K_audio   256-bit random; wraps per-recording file keys stored in halo.db
 └─ (optional) K_lock  Secure Enclave P-256 with .userPresence, for the "Lock library with Touch ID" mode
Recovery key (shown once, 128-bit base32; the user stores it) wraps K_db and K_audio into recovery.bin inside the container
```

- **Why the data protection keychain.** TN3137 (rev. 2026-09-24): default to it; it "has an access control model that's both easier to understand and better aligned with current platform norms". Access groups come from code-signing entitlements that "must be authorized by a provisioning profile", and a library's access is "determined by the entitlements of the host process's main executable". Another same-user process cannot claim Halo's access group without Halo's team-signed profile. Since macOS 26.4 the file-based keychain may also depend on protected entropy files in `/var/db/SystemKeys`. ([TN3137](https://developer.apple.com/documentation/technotes/tn3137-on-mac-keychains)) [H]
- **Cost:** a **Developer ID provisioning profile** embedded in `Halo.app`. That is a new item for report 08's signing section; its entitlements table lists only audio-input and apple-events. Fallback without a profile: the file-based login keychain. Its ACL trusts Halo's designated requirement, so other apps trigger a user prompt that users can wave through. [H]
- **Accessibility class.** Use `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`, as VoiceInk does for its secrets. Do **not** use `WhenUnlocked`: a meeting that keeps recording while the screen is locked must still be able to open connections. GRDB warns that a `DatabasePool` "may fail at any time as soon as the passphrase becomes unavailable" ([GRDB README](https://github.com/groue/GRDB.swift#encryption)). Keep `K_db` in memory for the process lifetime and open all connections up front. [H for GRDB, M for macOS lock semantics; Apple: "On devices with macOS, Data Protection isn't used directly to enforce these guarantees", [keychain data protection](https://support.apple.com/guide/security/keychain-data-protection-secb0694df1a/web)]
- **ThisDeviceOnly means a recovery key.** A Time Machine restore, a new Mac via Migration Assistant, or a keychain reset would otherwise leave an encrypted DB nobody can open. Offer the recovery key at onboarding, with an "I've saved it" check and a later reminder; anarlog uses the same pattern for sync ("Anarlog cannot read the recovery key", [docs](https://docs.anarlog.so/data-and-privacy.md)). Whether DP keychain ThisDeviceOnly items survive Migration Assistant is untested (spike S3). [M]
- **Touch ID or user presence.** Do not gate `K_db` with `.userPresence` by default; dictation must work instantly after login. Offer an opt-in "Lock library" mode: the library (meetings, notes, chat) needs Touch ID after idle. While locked, dictation keeps working and history is appended to an **encrypted inbox sealed to a Secure Enclave P-256 public key** (ECIES `eciesEncryptionCofactorX963SHA256AESGCM`, per [Apple's Secure Enclave guide](https://developer.apple.com/documentation/security/protecting-keys-with-the-secure-enclave)). It is merged on unlock. This copies iOS Class B ("protected unless open") semantics. P2. [M]
- **Do not keep a CryptoKit `SecureEnclave` key blob in a file as the only protection.** The blob can be used by any process on the same Mac that can read it, unless the key has an access-control policy. Store SE keys in the keychain under Halo's access group. [M, reasoning from Apple's docs]
- **Process ownership.** Exactly one process should open the DB and hold `K_db`: the app, or a "HaloStore" XPC service if report 10 splits processes. Other XPC services (ASR, LLM) receive only what they need over XPC. This resolves part of the process-isolation conflict between reports 02, 05, 10 and 11.

### 5.2 Other secrets

- **Hugging Face tokens.** `swift-huggingface` 1.0.1 (2026-11-18): `TokenProvider.environment` reads `HF_TOKEN`, `HF_TOKEN_PATH`, `$HF_HOME/token` and `~/.cache/huggingface/token` (plaintext files). `FileTokenStorage.default` writes plaintext `~/Library/Caches/huggingface/token.json`. `HuggingFaceAuthenticationManager` stores OAuth tokens as generic passwords with `kSecAttrAccessibleAfterFirstUnlock` **without** `kSecUseDataProtectionKeychain`, so on macOS they land in the file-based login keychain. Halo should use a `.custom` provider backed by its own DP-keychain item (ThisDeviceOnly). Reading the user's existing CLI token can be an explicit "import" action, never a silent fallback. Never write tokens to files or pass them to child processes. [H, source read 2026-11-30]
- **MCP secrets.** Keep report 06's `${keychain:NAME}` design. Add a UI label: values injected into a stdio server's `env` are visible to other same-user processes while it runs (section 3.4).
- **`mcp.json` integrity.** Store it inside the group container, so other-team processes cannot write it on macOS 27. Mirror a hash of the approved command and args for each server in the encrypted DB (report 06 already plans "pinned tool-definition hashes"). If the file's command or args no longer match the approved hash, re-prompt before launch. A same-user attacker who edits `mcp.json` should not gain code execution. [M]

---

## 6. Raw audio: encryption, retention and reliable deletion

### 6.1 What APFS on Apple silicon gives you

- "On a Mac with Apple silicon, Data Protection defaults to Class C but uses a volume key rather than a per-extent or per-file key, effectively re-creating the security model of FileVault for user data. Developers can also opt in to a higher protection class that uses a per-file or per-extent key." ([Apple Platform Security, Data Protection overview, published 2026-08-03](https://support.apple.com/guide/security/data-protection-overview-secf6276da8a/web)) [H]
- Experiment E6 (macOS 26.1): a default file reports `NSURLFileProtectionCompleteUntilFirstUserAuthentication`. A non-sandboxed ad-hoc binary can set `.complete` and `.completeUnlessOpen`, and the value sticks. A directory created with `.complete` passes the class to files made by Foundation, by `open(2)`, and by SQLite for `.db` and `-wal`, but `-shm` came out as Class C. [H]
- So **Class A on the audio directory gives every recording its own file key** (per Apple's guide) and makes the files unreadable after logout. It does not hide them from same-user processes during the session. [M]

### 6.2 Why "delete the file" is not enough

1. **Local snapshots.** Time Machine makes hourly local APFS snapshots and deletes them after 24 hours. "No folders or files can be excluded from APFS snapshots", because snapshots "always capture the entire volume" ([Eclectic Light, 2026-01-06](https://eclecticlight.co/2026/01/06/exclude-or-include-items-in-backup-search-icloud-drive-and-quicklook-preview/); [2025-01-07](https://eclecticlight.co/2025/01/07/why-all-the-snapshots/)). A deleted recording stays in up to 24 hourly snapshots. Reading a snapshot needs privileges, but the data is there. [H for behavior, M for the exact retention on every config]
2. **Time Machine backups** keep deleted files according to the backup's own retention, on a disk whose encryption is optional. [H]
3. **Flash.** Apple removed Secure Empty Trash in OS X 10.11 because secure deletion on flash storage could not be guaranteed, and `srm` is no longer shipped ([summary with Apple security note](https://www.macworld.com/article/226835/how-to-replace-secure-empty-trash-in-os-x-el-capitan.html); [EFF guide](https://ssd.eff.org/module/how-delete-your-data-securely-macos)). Overwriting is pointless on an SSD with wear leveling. [H]

### 6.3 Crypto-shredding design (recommended)

- Each recording (and each dictation clip, if kept) gets a random 256-bit **file key**. The key is stored in `halo.db` (SQLCipher) wrapped by `K_audio`. The audio file is a chunked AEAD container: a header (version, recording ID, wrapped-key reference, nonce prefix), then fixed-size frames (for example 64 KiB or 1 s of audio), each sealed with **AES-256-GCM via CryptoKit**, with nonce = prefix plus frame counter and AAD = header hash plus frame index. A crash loses at most the last partial frame, which keeps report 03's "journaled, crash-safe capture" requirement. Frames can be decrypted independently, so click-to-play can seek. AES-GCM runs at GB/s on Apple silicon, against a stream of 192 KB/s per float32 track.
- Alternative for finalized files: Apple Encrypted Archive (AppleArchive, macOS 12+) with the symmetric `AEA_PROFILE__HKDF_SHA256_AESCTR_HMAC__SYMMETRIC__NONE` profile and `AEADecryptionRandomAccessInputStreamOpen` for random access (SDK headers, MacOSX26.0.sdk). It needs a finalized archive, so it is a poor fit for live capture. [H for API presence, M for fit]
- **Retention expiry is one transaction:** delete the recording row and its wrapped file key (with `secure_delete` and FTS5 `secure-delete` on), then unlink the file, then checkpoint the WAL. Once the key row is gone, any leftover copy of the audio (snapshot, flash remnant, a backup that slipped through) is undecryptable, **except** in DB snapshots or backups taken before expiry, which still hold the wrapped key. Close that window by excluding audio from Time Machine (so no backup holds audio plus key together) and by stating the 24 h local-snapshot window in the privacy docs. A stronger P2 option keeps per-day "epoch" keys in the keychain instead of the DB, so expiring a day deletes one keychain item. [M]
- Plaintext must never touch disk: no `AVAudioFile` writes to `NSTemporaryDirectory()`. The per-user temp folder under `/var/folders` is readable by same-user processes and lies outside the group container. Encode in memory and write only sealed frames. Check with `fs_usage` (spike S4). [M]

### 6.4 Defaults (input to report 03's retention policies)

| Data | Proposed default | User options | Why |
|---|---|---|---|
| Dictation audio | Discard after successful insertion. Keep for 24 h only if insertion failed, for retry. | Off / 24 h / 7 d | Granola's default deletes dictation audio after 24 h and keeps it "encrypted, stays on this computer" ([Granola docs](https://docs.granola.ai/help-center/voice-typing/dictation-history-and-privacy)) |
| Dictation text history | 30 days, rolling | Off / 24 h / 7 d / 30 d / forever | Granola offers Off, 24 h or "Delete immediately"; Muesli has a Privacy mode |
| Meeting audio | 30 days (allows report 04's post-meeting Ultra re-transcription and click-to-play) | Don't save / 1 d / 7 d / 30 d / forever | anarlog offers Don't save, 1 day, 3 days, 1 week, 1 month, Forever ([docs](https://docs.anarlog.so/data-and-privacy.md)) |
| Transcripts, notes, summaries | Until the user deletes them | Per-meeting "delete audio, keep text" (report 03) | Core value |
| Voiceprints | Opt-in; deleted with the person | Per-person delete | Biometric (report 03) |

---

## 7. Backups, iCloud, Spotlight and other leaks

### 7.1 Time Machine

- `URLResourceValues.isExcludedFromBackup = true` wrote the sticky xattr `com.apple.metadata:com_apple_backup_excludeItem` (value `com.apple.backupd`) on a scratch file (experiment E6). `tmutil isexcluded` reported it excluded. (The control file also showed as excluded, because `/private/tmp` is a standard exclusion, so `tmutil` was not a discriminating check there.) [H]
- Apple, in a page written for iCloud Backup that applies to the same resource key: the flag is "guidance to the system about which files and directories it can exclude; it's not a mechanism to guarantee those items never appear in a backup", and "certain file operations can reset resource values, make sure you set an excluded file's resource values each time you save it" ([Apple](https://developer.apple.com/documentation/foundation/optimizing-your-app-s-data-for-icloud-backup)). Set it on the **directory** and re-assert it at launch. The `.nobackup` name suffix also works on Sequoia and Tahoe per Eclectic Light. [H]
- **Policy:** exclude `Audio/`, `Staging/`, `Cache/` and `Models/` (re-downloadable). Back up `halo.db` (ciphertext) and `recovery.bin`. With a ThisDeviceOnly key, a backup restored to a different Mac opens only with the recovery key, by design.

### 7.2 Spotlight and QuickLook

- **Spotlight indexes `~/Library/Application Support`.** `mdfind -onlyin ~/Library/Application\ Support -count "kMDItemContentTypeTree == 'public.plain-text'"` returned **31,482**; Group Containers and Containers are indexed too. Any Markdown or text transcript, export or log Halo writes there becomes searchable by any process through `mdfind`. That includes a Seatbelt-wrapped MCP server, which can still talk to `mds`. [H, experiment]
- Mechanisms: append `.noindex` to a folder name; Spotlight Privacy list (user-side); dot-prefixed folders ([Eclectic Light, 2026-01-06](https://eclecticlight.co/2026/01/06/exclude-or-include-items-in-backup-search-icloud-drive-and-quicklook-preview/)). SQLite files and AEAD blobs have no Spotlight importer, so encrypted storage is invisible either way. **Policy:** name the data root `HaloData.noindex`; write no plaintext files. User-initiated exports go where the user chooses, with a warning. [M]
- QuickLook: "There's currently no proven way to exclude any file or folder from QuickLook's reach" (same source). Ciphertext makes this moot. [M]
- Core Spotlight donation (App Intents, MacWhisper-style transcript search, report 02) is opt-in only. Donated text enters the system index outside Halo's control. [M]

### 7.3 iCloud

`~/Library/Application Support` and Group Containers are not part of iCloud Drive Desktop and Documents sync. Halo should not adopt CloudKit for the library. Note that **Muesli can sync dictations via CloudKit** when iCloud sync is on (`iCloud.com.mueslihq.muesli` in its entitlements; its privacy policy says saved dictations "continue to sync when iCloud sync is enabled"). Exports into `~/Documents` can be synced by iCloud Drive; say so in the export dialog. [M]

### 7.4 Embeddings are as sensitive as the text

"Text Embeddings Reveal (Almost) As Much As Text" (Morris et al., EMNLP 2023, [arXiv 2310.06816](https://arxiv.org/abs/2310.06816)) recovers 92% of 32-token inputs exactly and recovers full names from clinical notes. Embeddings must live inside SQLCipher, never in a side-car plaintext vector file. If report 06 later adopts USearch or HNSW files, they must be encrypted or memory-only. [H]

### 7.5 Clipboard, logs, temp and caches

- **Clipboard.** Paste-based insertion (report 07) puts dictated text on the pasteboard, where clipboard managers and macOS 26 Spotlight clipboard history persist it. Mark Halo's pasteboard items with `org.nspasteboard.ConcealedType` and `org.nspasteboard.TransientType` (report 07 found Spotlight's history skips them) and restore the previous contents. [M, from report 07]
- **Unified log.** Dynamic strings are redacted by default ([Apple](https://developer.apple.com/documentation/os/generating-log-messages-from-your-code)). Rule: never interpolate transcript, dictation, entity or tool-argument text with `privacy: .public`; use `.private(mask: .hash)` for correlation. Muesli's `ContentPrivacy` redacts errors in logs while Privacy mode is on, which is a good pattern. [H]
- **Temp files.** SQLite: `PRAGMA temp_store = MEMORY` (already the SQLCipher default, `TEMP_STORE=2`). LLM: do not persist KV or prompt caches unless they sit encrypted inside the container. Exports: write straight to the user's chosen destination.
- **Crash reports** do not contain heap memory, but `fatalError("\(text)")` messages do. Never interpolate user content into assertion messages.
- **File modes.** SQLite created test databases as `-rw-r--r--` (0644), as Wispr's `flow.sqlite` was. `~/Library` is 0700, so this is defense in depth only, but Halo should create its data root as 0700 and set `umask(077)` early.

---

## 8. What competitors do

| Product (version, date) | Local store | Encrypted at rest by the app? | Audio | Retention and deletion | Sandboxed? | Source |
|---|---|---|---|---|---|---|
| **Wispr Flow** (1.4.752, 2026-04) | `~/Library/Application Support/Wispr Flow/flow.sqlite`, **694 MB**, `-rw-r--r--`; `History` table with `audio` BLOB (198 MB), `asrText`, `formattedText`, `textboxContents` ("Full contents of the text field"), `axText`, `axHTML`, `screenshot` BLOB | No sign of encryption (queried directly with `sqlite3`) | In the DB | Not described | Electron plus Swift helper | [Wensen Wu forensic write-up](https://wensenwu.com/thoughts/wispr-flow-investigation) [M, single source] |
| **VoiceInk** (v2.27, 2026-11-11; GPL-3.0, studied only) | SwiftData `default.store`, `dictionary.store`, `stats.store` in `~/Library/Application Support/com.prakashjoshipax.VoiceInk/` | No. API keys go to the DP keychain with `AfterFirstUnlockThisDeviceOnly`. UserDefaults values are "obfuscated" with Base64 plus a serial-number salt, which is not encryption. | `Recordings/<uuid>.wav` | Opt-in audio cleanup after N days (`FileManager.removeItem`); opt-in transcript cleanup after N minutes | No (`app-sandbox` false) | [repo](https://github.com/Beingpax/VoiceInk) (`VoiceInk.swift`, `AudioCleanupManager.swift`, `Obfuscator.swift`, `KeychainService.swift`) [H] |
| **Muesli** (0.8.6, 2026-11-08; MIT) | `~/Library/Application Support/Muesli/muesli.db`, system SQLite (`linkedLibrary("sqlite3")`) | No | Mic and system WAV paths in the DB; deleted after processing unless retained | "Privacy mode" makes new dictations, chats and recaps ephemeral and redacts logs. Dictations can sync via **CloudKit**. Exposes data to agents through `muesli-cli`. | No | [repo](https://github.com/Muesli-HQ/muesli) (`database-schema.md`, `ContentPrivacy.swift`, `scripts/Muesli.entitlements`), [privacy policy, 2026-11-12](https://github.com/Muesli-HQ/muesli/blob/main/docs/privacy.html) [H] |
| **anarlog** (desktop_v2.0.4, 2026-11-30; MIT) | `~/Library/Application Support/anarlog/app.db` (SQLite via sqlx) | No. Its questionnaire says local data at rest is "Protected by operating-system storage and endpoint disk encryption (FileVault, BitLocker)". API keys are in the OS credential store. Cloud Sync replicas are E2EE with a user-held recovery key. | Session audio files | Don't save / 1 d / 3 d / 1 w / 1 m / Forever; "If cleanup fails, Anarlog reports the failure and retries instead of claiming the audio was deleted" | No (entitlements include JIT, no sandbox) | [security questionnaire](https://docs.anarlog.so/enterprise/security-questionnaire.md), [data and privacy](https://docs.anarlog.so/data-and-privacy.md), [repo](https://github.com/fastrepl/anarlog) [H] |
| **Granola** (cloud product) | Notes "cached locally on your device"; canonical copy on AWS (US) | Dictation audio: "Saved audio is encrypted, stays on this computer, and is deleted after 24 hours". A secondary source says the notes cache moved from plaintext `cache-v3.json` to `cache-v6.json.enc` between March and June 2026. | No meeting audio kept ("We never retain audio recordings") | Dictation history: Off / 24 h / Delete immediately | n/a (Electron) | [dictation privacy](https://docs.granola.ai/help-center/voice-typing/dictation-history-and-privacy), [security FAQ](https://docs.granola.ai/help-center/consent-security-privacy/security-privacy-data-faqs.md) [H]; [superframeworks, 2026-09-26](https://superframeworks.com/articles/granola-encrypted-local-notes) [L] |

**Takeaways.** (1) No local-first competitor encrypts its local database; all of them rely on FileVault. (2) Granola, the cloud product, is the one encrypting local caches and audio. (3) anarlog's honest wording ("reports the failure and retries instead of claiming the audio was deleted") and its recovery-key E2EE are worth copying. (4) VoiceInk's "obfuscation" is the anti-pattern: do not call encoding "encryption". Halo can claim, truthfully: "Your library is encrypted on your Mac with a key only Halo can use. Other apps, and the tools you connect, cannot read it."

---

## 9. Recommended design for Halo

### 9.1 Layout

```
~/Library/Group Containers/group.<reverse-dns>.halo/        # via containerURL(forSecurityApplicationGroupIdentifier:)
  HaloData.noindex/                                       # 0700; Spotlight-excluded by name
    halo.db, halo.db-wal, halo.db-shm                     # SQLCipher 4.x, raw key, HMAC_SHA256, FTS5 secure-delete
    recovery.bin                                          # K_db and K_audio wrapped by the user's recovery key
    mcp.json                                              # report 06 format; ${keychain:NAME} secrets only
    Audio/              (Class A, excluded from backup)   # chunked AES-GCM files, one key per recording
    Staging/            (Class A, excluded from backup)   # in-flight capture frames (already sealed)
    Exports.tmp/        (excluded from backup)            # never plaintext; cleared at launch
  Models/               (excluded from backup)            # public weights; SHA-256 verified (reports 05, 08)
```

Models go in the container too. They are not secret, but on macOS 27 other teams' processes cannot write there, which protects against a same-user process swapping weights (an integrity attack). Report 08's opt-in reuse of `~/.cache/huggingface` should be labeled as weaker and verified by hash at load. This settles the 05 versus 08 model-path conflict in favor of the container: `Models/<repo>@<revision>/` (08's layout) under the group container.

### 9.2 Entitlements and signing (adds to report 08 §8.2)

| Item | Value | Why |
|---|---|---|
| `com.apple.security.application-groups` | `group.<reverse-dns>.halo` (or `<TeamID>.halo` without a profile) | Container protection on 15+ |
| `keychain-access-groups` / `com.apple.application-identifier` | `<TeamID>.<bundle id>` | Data protection keychain |
| Developer ID provisioning profile | Embedded `embedded.provisionprofile` | Required to authorize the two above (TN3137; Apple app group docs) |
| Hardened runtime, no `get-task-allow` in Release | As in report 08 | Blocks debugger attach and injection |

### 9.3 Startup sequence

1. `umask(077)`. Resolve the container. If it is missing or the system denies it (stale container metadata in development), fail closed with a diagnostic; never fall back to Application Support.
2. Load `K_db` from the DP keychain. On first run, generate keys and show the recovery-key screen. If the keychain item is missing but `halo.db` exists, show "Enter recovery key".
3. Open the GRDB `DatabasePool` (forked GRDB plus SQLCipher). In `prepareDatabase`: `sqlite3_key_v2` with raw bytes, `cipher_hmac_algorithm = HMAC_SHA256` (set at creation and on every open), `cache_size`, `secure_delete = FAST`, `temp_store = MEMORY`. Verify with `PRAGMA cipher_version` that SQLCipher is linked, then read the first 16 bytes of the file to confirm they are **not** `SQLite format 3` (guards against the silent-plaintext trap in section 4.1).
4. Re-assert `isExcludedFromBackup` on `Audio/`, `Staging/`, `Exports.tmp/` and `Models/`, and Class A on `Audio/` and `Staging/`.
5. Run retention: crypto-shred expired recordings, purge expired dictation history, `wal_checkpoint(TRUNCATE)`.
6. Check FileVault (`fdesetup isactive` or the equivalent API) and warn once if it is off.

### 9.4 Spawning stdio MCP servers (amends report 06 §A2)

- `posix_spawn` with `POSIX_SPAWN_CLOEXEC_DEFAULT` plus `posix_spawnattr_setpgroup`; `dup2` only stdin, stdout and stderr.
- A clean environment: the resolved PATH, `HOME`, the server's declared `env` (Keychain-substituted) and nothing of Halo's.
- Wrap by default with a Seatbelt profile that denies `file-read*` and `file-write*` on the group container, `~/Library/Keychains`, and Halo's Application Support and Caches. Users can turn it off per server, with a warning. Report 06's srt-based network filter layers on top.
- Spike S1 decides whether to also disclaim TCC responsibility.

### 9.5 Ingestion policy (input to report 06 Q1)

At-rest protection makes **storing** dictation history acceptable. It does nothing for the **agent egress** channel. Recommendation:

- Dictation history: stored (encrypted), 30 days by default.
- Graph ingestion of dictations made into **other apps**: **off by default**, with a per-app allowlist and "promote to memory". Halo-native notes and meetings are ingested by default.
- Never capture secure-input fields (report 06). Ship a default exclusion list (password managers, banking, Keychain Access, Terminal sudo prompts) plus the incognito toggle on the floating bar.

### 9.6 Deletion and the user-facing claim

"Delete" in the UI means: rows and keys deleted, FTS5 entries removed, file unlinked, WAL checkpointed. The privacy page says plainly that "macOS keeps hourly local snapshots for up to 24 hours; deleted recordings in those snapshots are encrypted and their keys are gone". Never promise "secure erase".

### 9.7 What not to do

- No `PRAGMA key` on system SQLite (silent plaintext).
- No passphrase-derived keys per connection (102 ms PBKDF2 each).
- No plaintext Markdown mirror of notes in the container (Spotlight, QuickLook, FDA tools). Markdown export is an explicit user action.
- No CloudKit sync of the library.
- No `privacy: .public` logging of content.
- No "obfuscation" presented as encryption.

### 9.8 Halo's own access surfaces

Every way to read the library without the files must be authenticated and policy-checked:

- **Local MCP server** (if Halo exposes its memory to Claude Desktop and similar, as anarlog does): stdio only, launched by the client and talking to Halo over an XPC connection that checks the peer's code signature. Show and log every request.
- **CLI:** an XPC client of the app, not a direct DB reader. Muesli's `muesli-cli` reading the DB directly is not a pattern to copy.
- **App Intents and Shortcuts:** read intents need user confirmation for bulk export.
- **localhost:** no localhost HTTP server.
- **URL schemes:** must never return data.

### 9.9 Tests and CI checks

- A unit test that opens a fresh DB through Halo's `DatabasePool` factory and asserts the file header is not `SQLite format 3` and that `PRAGMA cipher_version` is non-empty.
- A test that FTS5 `secure-delete` is on for every FTS table (`SELECT * FROM <t>_config`).
- A test that spawned MCP servers inherit only fds 0 to 2 (reuse the experiment E3 approach).
- A grep-based lint: no `privacy: .public` near transcript-typed values; no `NSTemporaryDirectory` in the audio pipeline.

---

## 10. Effect on other reports and the known conflicts

| Report / conflict | Effect of this research |
|---|---|
| **03 retention policies "without a mechanism"** | Mechanism: per-recording crypto-shredding, plus `secure_delete` and FTS5 `secure-delete`, plus Time Machine exclusion of audio. Defaults in section 6.4. |
| **06: stdio MCP servers run as the user with full access** | Confirmed, and worse than stated: they likely inherit Halo's TCC grants, can read env secrets of sibling servers, and inherit leaked descriptors under raw `posix_spawn`. Mitigations in sections 3.4 and 9.4. Container plus SQLCipher means a malicious server reads only ciphertext, unless it goes through the agent. |
| **06 Q1 (dictation ingestion default)** | Store yes (encrypted, 30 days). Ingest other-app dictations into the graph: opt-in or allowlist (section 9.5). |
| **06: sqlite-vec blocked on system SQLite** | SQLCipher's binary has `ENABLE_LOAD_EXTENSION`, so sqlite-vec can be registered per connection. Keep SQL-level `load_extension()` disabled and register statically. |
| **05 vs 08 model storage** | Use 08's `Models/<repo>@<revision>/` layout inside the group container, excluded from backup. Hash at load if the opt-in shared HF cache is used. |
| **08 signing** | Add the app group and keychain entitlements and a Developer ID provisioning profile (section 9.2). |
| **Process isolation (02, 05, 07, 10, 11)** | One owner process for `halo.db` and `K_db`. XPC services can share the group container if entitled, but should not hold the DB key. |
| **Toolchain conflict** | Not affected. GRDB 7.12.1 needs Swift 6.1 or later; SQLCipher.swift declares tools 6.0. Both work with Swift 6.2 / Xcode 26 and with Xcode 27.x. |
| **Screen Recording conflict (07 vs 11)** | If OCR screenshots are ever stored, they are A4-class data and go in the encrypted DB with the dictation retention. Wispr's `screenshot` column is the cautionary example. |

---

## 11. Spikes

| ID | Question | Pass criteria |
|---|---|---|
| **S1** | Do Halo's child processes get its group container and TCC grants, and do Seatbelt or responsibility disclaim stop that? Build a Developer-ID-signed stub with the app group, on clean macOS 26.x and 27.x VMs. Test (a) Terminal `cat`, (b) a `node` child via `Process`, (c) a child with `responsibility_spawnattrs_setdisclaim`, (d) a child under the Seatbelt profile, (e) a child trying to record the mic. | (a) prompts on 26 and is denied on 27; (c) and (d) are denied without a prompt; outcome of (b) and (e) documented |
| **S2** | GRDB fork plus SQLCipher.swift 4.20.0 in the Xcode project: `DatabasePool` WAL, `ValueObservation`, FTS5 trigram, report 06 schema; re-run section 4.3 on an M1 8 GB machine with Halo's planned cache sizes | Retrieval p95 cold-cache overhead under 20 ms; launch vector load under 400 ms at 50k chunks |
| **S3** | DP keychain item `AfterFirstUnlockThisDeviceOnly` with a Developer ID profile: availability with the screen locked during a recording; behavior after Migration Assistant and after a Time Machine restore to another Mac | Recording never fails with the screen locked; the recovery-key flow restores the library |
| **S4** | Chunked AES-GCM audio writer: crash mid-recording, seek, CPU cost; `fs_usage` shows no plaintext audio written anywhere | Recovered audio equals the input up to the last full frame; under 1% CPU |
| **S5** | `HaloData.noindex` inside a group container is not indexed (`mdfind` finds nothing after `mdimport`); Time Machine skips `Audio/` (dry-run backup) | Zero hits; excluded |
| **S6** | SQLCipher 5.0 (AES-GCM) versus 4.20 on the same benchmark once 5.0 is stable | Decide on migration |

---

## 12. Open questions for the user

1. **Recovery key UX.** Is it acceptable that losing both the Mac's keychain (new Mac, reset) and the recovery key means losing the library? The alternative is a non-ThisDeviceOnly key that may travel with migrations, which is weaker.
2. **Default meeting-audio retention:** 30 days (proposed), 7 days, or "don't save" like Granola?
3. **Should Halo ship the opt-in "Lock library with Touch ID" mode** in v1 or later?
4. **Is the private disclaim API acceptable** if spike S1 shows children otherwise read the container and inherit the mic?
5. **Back up the encrypted DB to Time Machine by default?** Proposed: yes (ciphertext). Audio: no.

---

## 13. Proposed CLAUDE.md and README text

The relayed user request asks for a CLAUDE.md and README that are always up to date. As of 2026-11-30 the repo has neither at its root (checked with `ls`). The orchestrator should create them and keep the lines below in sync with this report. I did not create them, because this task may write only this report.

**CLAUDE.md, "Data protection" section (paste as is):**

```
## Data protection (see docs/research/gap-local-data-protection.md)
- All user data lives under the app group container (containerURL(forSecurityApplicationGroupIdentifier:)) in HaloData.noindex/. Never write user content to ~/Library/Application Support, NSTemporaryDirectory(), ~/Documents or Caches.
- The database is SQLCipher (forked GRDB + sqlcipher/SQLCipher.swift). Never call PRAGMA key on system SQLite: it silently writes plaintext. Tests assert the DB header is not "SQLite format 3".
- DB and audio keys live only in the data protection keychain (kSecUseDataProtectionKeychain, AfterFirstUnlockThisDeviceOnly). Raw 256-bit keys, never passphrases. Keys never go into env vars, logs, files or child processes.
- Audio is written only as sealed AES-GCM frames with a per-recording key; retention expiry deletes the key row first (crypto-shredding). Audio, staging, exports and models are excluded from Time Machine.
- FTS5 tables use 'secure-delete'; connections use secure_delete=FAST and temp_store=MEMORY.
- Spawn MCP servers with POSIX_SPAWN_CLOEXEC_DEFAULT, a clean env and the Seatbelt deny profile for Halo's paths.
- Logging: never use privacy: .public for transcript, dictation, entity or tool-argument text.
- Update README "Privacy and data" and this section in the same commit as any change to storage paths, entitlements, keys, retention or MCP spawning.
```

**README, "Privacy and data" section (draft):**

```
## Privacy and data
Halo runs entirely on your Mac. Your library (meetings, transcripts, dictation history, memory graph) is stored in
Halo's protected app group container and encrypted with SQLCipher using a key kept in your Mac's keychain that only
Halo can use. Other apps cannot read it, and tools you connect through MCP run with Halo's data folders blocked.
Recordings are encrypted with one key per recording; when a recording expires or you delete it, its key is destroyed.
macOS may keep hourly local snapshots for up to 24 hours; recordings inside them stay encrypted and their keys are gone.
Audio is excluded from Time Machine; your encrypted library is backed up. Save your recovery key: without it a library
restored to another Mac cannot be opened. Turn on FileVault for protection if your Mac is lost or stolen.
```

---

## 14. Sources

Apple (dates as shown on the pages):
- WWDC23 10053 "What's new in privacy" (June 2023): https://developer.apple.com/videos/play/wwdc2023/10053/
- WWDC24 10123 "What's new in privacy" (June 2024), app group container protection at 12:23: https://developer.apple.com/videos/play/wwdc2024/10123/
- macOS Sequoia 15 release notes, System Integrity Protection (114586798): https://developer.apple.com/documentation/macos-release-notes/macos-15-release-notes
- macOS 15.1 release notes (131606564): https://developer.apple.com/documentation/macos-release-notes/macos-15_1-release-notes
- macOS 27 Golden Gate release notes (161835690, 178668601, 184660124, 90775556): https://developer.apple.com/documentation/macos-release-notes/macos-27-release-notes
- macOS 27.3 beta 3 release notes, Privacy & Security (192585326): https://developer.apple.com/documentation/macos-release-notes/macos-27_3-release-notes
- macOS 26.0 to 26.6 release notes (checked, no app-data changes found): https://developer.apple.com/documentation/macos-release-notes
- Accessing app group containers (Xcode docs): https://developer.apple.com/documentation/xcode/accessing-app-group-containers
- TN3137 On Mac keychain APIs and implementations (rev. 2026-09-24): https://developer.apple.com/documentation/technotes/tn3137-on-mac-keychains
- kSecUseDataProtectionKeychain: https://developer.apple.com/documentation/security/ksecusedataprotectionkeychain
- Protecting keys with the Secure Enclave: https://developer.apple.com/documentation/security/protecting-keys-with-the-secure-enclave
- Optimizing your app's data for iCloud Backup (isExcludedFromBackup caveats): https://developer.apple.com/documentation/foundation/optimizing-your-app-s-data-for-icloud-backup
- Generating log messages from your code (privacy): https://developer.apple.com/documentation/os/generating-log-messages-from-your-code
- Hardened Runtime: https://developer.apple.com/documentation/security/hardened-runtime ; Resolving common notarization issues (get-task-allow): https://developer.apple.com/documentation/security/resolving-common-notarization-issues
- AppleArchive (ArchiveEncryptionContext; `AEADecryptionRandomAccessInputStreamOpen` in MacOSX26.0.sdk headers): https://developer.apple.com/documentation/applearchive
- Apple Platform Security, Data Protection overview (published 2026-08-03): https://support.apple.com/guide/security/data-protection-overview-secf6276da8a/web
- Apple Platform Security, Data Protection classes (2024-12-19): https://support.apple.com/guide/security/data-protection-classes-secb010e978a/web
- Apple Platform Security, Volume encryption with FileVault (2026-01-28): https://support.apple.com/guide/security/volume-encryption-with-filevault-sec4c6dc1b6e/web
- Apple Platform Security, Keychain data protection (2024-12-19): https://support.apple.com/guide/security/keychain-data-protection-secb0694df1a/web
- Apple Platform Deployment, Manage FileVault with device management (2026-09-17; FileVault on by default in Setup Assistant on 26.4+): https://support.apple.com/guide/deployment/dep0a2cb7686/web

Apple Developer Forums (Apple DTS answers):
- On File System Permissions (rev. 2026-09-18): https://developer.apple.com/forums/thread/678819
- App Groups: macOS vs iOS: Working Towards Harmony (rev. 2025-08-12): https://developer.apple.com/forums/thread/721701
- macOS 27 Chrome and Firefox Application Support denial is "an intentional change" (Sep 2026): https://developer.apple.com/forums/thread/847030
- TCC responsibility follows child to parent (Oct to Nov 2025): https://developer.apple.com/forums/thread/805245
- Custom SBPL sandboxes "not something we support" (Oct 2026): https://developer.apple.com/forums/thread/852895
- Group containers record their creator's identity (Sep 2025): https://developer.apple.com/forums/thread/801461
- Developer ID profiles and app groups (Jan 2025): https://developer.apple.com/forums/thread/773094
- TCC.db unreadable on macOS 27 (Aug 2026): https://developer.apple.com/forums/thread/841091

SQLite, SQLCipher, GRDB:
- GRDB.swift 7.12.1 (2026-11-30) README "Encryption" and Package.swift "GRDB+SQLCipher" comments: https://github.com/groue/GRDB.swift
- SQLCipher.swift 4.20.0 (2026-10-27), BSD-style license: https://github.com/sqlcipher/SQLCipher.swift
- SQLCipher core releases (4.20.0 2026-10-27; 5.0.0-beta 2026-09-15; 5.0.0-beta.1 2026-10-22): https://github.com/sqlcipher/sqlcipher/releases
- Zetetic performance guidance: https://www.zetetic.net/sqlcipher/performance/
- SQLite3 Multiple Ciphers 2.7.1 (2026-11-15), MIT: https://github.com/utelle/SQLite3MultipleCiphers
- SQLite Encryption Extension: https://sqlite.org/com/see.html
- FTS5 secure-delete option: https://www.sqlite.org/fts5.html ; PRAGMA secure_delete: https://www.sqlite.org/pragma.html#pragma_secure_delete
- DuckDuckGo GRDB fork (stale, last push 2025-03-28): https://github.com/duckduckgo/GRDB.swift

Other:
- Qt blog, "The curious case of the responsible process" (2022-02-04, updated 2024-06-11): https://www.qt.io/blog/the-curious-case-of-the-responsible-process
- MCP specification 2025-11-25, Security Best Practices: https://modelcontextprotocol.io/specification/2025-11-25/basic/security_best_practices
- Morris et al., "Text Embeddings Reveal (Almost) As Much As Text", EMNLP 2023: https://arxiv.org/abs/2310.06816
- Eclectic Light: exclusions (2026-01-06) https://eclecticlight.co/2026/01/06/exclude-or-include-items-in-backup-search-icloud-drive-and-quicklook-preview/ ; snapshots (2025-01-07) https://eclecticlight.co/2025/01/07/why-all-the-snapshots/ ; what isn't backed up (2025-05-02) https://eclecticlight.co/2025/05/02/what-isnt-backed-up/
- EFF, deleting data on macOS: https://ssd.eff.org/module/how-delete-your-data-securely-macos ; Macworld on the Secure Empty Trash removal: https://www.macworld.com/article/226835/how-to-replace-secure-empty-trash-in-os-x-el-capitan.html
- swift-huggingface 1.0.1 (2026-11-18), `TokenProvider.swift`, `TokenStorage.swift`, `HuggingFaceAuthenticationManager.swift`: https://github.com/huggingface/swift-huggingface

Competitors:
- Wispr Flow forensic write-up (v1.4.752, April 2026): https://wensenwu.com/thoughts/wispr-flow-investigation
- VoiceInk v2.27 (GPL-3.0, studied only): https://github.com/Beingpax/VoiceInk
- Muesli 0.8.6 (MIT): https://github.com/Muesli-HQ/muesli
- anarlog desktop_v2.0.4 (MIT): https://github.com/fastrepl/anarlog ; https://docs.anarlog.so/data-and-privacy.md ; https://docs.anarlog.so/enterprise/security-questionnaire.md ; https://anarlog.so/security (updated 2026-11-25)
- Granola: https://docs.granola.ai/help-center/voice-typing/dictation-history-and-privacy ; https://docs.granola.ai/help-center/consent-security-privacy/security-privacy-data-faqs.md ; secondary: https://superframeworks.com/articles/granola-encrypted-local-notes (2026-09-26)

---

## Appendix A: Experiments (macOS 26.1 25B78, M4 Max, Xcode 26.0.1)

All under `/private/tmp/claude-501/-Users-cameronkeith--paradev-projects-notwsprflow/a7855bd6-8353-4468-90d0-3370ca59e796/scratchpad/bench/gap-local-data-protection/`.

| ID | What | Files | Result |
|---|---|---|---|
| E1 | System SQLite codec | `src/opts.c`, `src/syskey.c`, `syskey.db` | Compile options include `CODEC=see-cccrypt` and `HAS_CODEC_RESTRICTED`; `PRAGMA key` gives rc=0 but writes a plaintext file |
| E2 | SQLCipher vs SQLite benchmark | `src/bench.c`, `src/summarize.py`, `results.csv`, `results2.csv`, `results3.csv`; official binary in `dl/sqlcipher/` (SHA-256 matches the package manifest) | Section 4.3 |
| E3 | Descriptor inheritance | `src/fdinherit.swift`, `exp_fd_2/` | SQLite fds are CLOEXEC; FileHandle and `open(2)` fds are not; `Process` passes none; raw `posix_spawn` passes all non-CLOEXEC |
| E4 | Env visibility | `src/sleeper.c` | `ps eww` shows the env of a same-user ad-hoc binary but not of `/bin/sleep` |
| E5 | Seatbelt deny profile | `exp_seatbelt_1/` | `sandbox-exec` denies the path for the child and the grandchild |
| E6 | Data Protection classes and backup exclusion | `src/fileprot.swift`, `src/dirprot.swift`, `exp_fileprot_2/`, `exp_dirprot_1/` | Default Class C; Class A and B settable by a non-sandboxed binary; directory class inherited (except `-shm`); sticky backup-exclusion xattr written |
| E7 | Spotlight coverage | `mdfind -count` queries | 31,482 plain-text items indexed under Application Support; Containers and Group Containers indexed too |

Not run, deliberately: probes that would have triggered TCC consent prompts on the user's screen (reading other apps' containers from a process without grants), and anything that writes outside the scratch directory (creating a group container, keychain items, Time Machine snapshots).
