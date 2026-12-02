# 06: Agent with tools (MCP) and the adaptive context graph

Research report for Halo (native macOS, Swift 6.2 / SwiftUI, Apple Silicon, fully local).
Last verified: 2026-11-30. Dev machine: M4 Max, 48 GB, macOS 26.1, Xcode 26.0.1.

Confidence tags: **(H)** verified against a primary source (repo, spec, vendor docs, local SDK header), **(M)** credible secondary source or partial verification, **(L)** estimate, vendor marketing, or single unreplicated claim. Every version is given with its release date.

---

## 0. TL;DR (decisions this report recommends)

1. **MCP client:** use the official `modelcontextprotocol/swift-sdk`, pinned to **0.12.1 (2026-05-07)**, behind a thin `MCPHost` actor so Halo can move to **1.0.0** when it is tagged. 1.0.0 is an open draft PR (#372, opened 2026-11-25) that adds the stateless **2026-07-28** spec and keeps the older revisions working. (H)
2. **Distribution:** stdio MCP servers (`npx`, `uvx`, `docker`) cannot run usefully from an App Sandboxed app, because child processes inherit the parent's sandbox. Halo ships as a **non-sandboxed, Hardened Runtime, notarized Developer ID app**. It resolves the user's login-shell `PATH`, and it can optionally wrap each stdio server in a Seatbelt profile. (H for inheritance, M for the wrapping approach)
3. **Config:** read and write a `mcp.json` with a top-level `mcpServers` object, the format used by Claude Desktop, Claude Code, Cursor and LM Studio. Halo can import from Claude Desktop's file and VS Code's `servers` format. Secrets go in the Keychain, and Halo-only policy goes in the database, so the JSON stays portable. (H)
4. **Agent runtime:** use the model's **native chat-template tool calls**, parsed by `mlx-swift-lm` **3.33.0 (2026-11-17)** `ToolCallProcessor` with strict schema validation. Grammar constraints (`MLXGuidedGeneration`, XGrammar) apply **only inside tool-call spans** (structural tags), so free-text reasoning is not forced into JSON. ReAct is only the fallback for models that have no tool template. (H for the APIs, M for the design)
5. **Small-model reliability:** offer **at most about 8 tools per turn**, picked by a router (core built-ins plus retrieved MCP tools). Cap the loop at 8 steps, add per-tool timeouts, detect loops, feed validation errors back for self-repair (at most 2 tries), and truncate tool output. (M)
6. **Safety:** design around the "lethal trifecta" / "Rule of Two". After untrusted content enters a turn (web fetch, open-world MCP results), the turn is **tainted**: every external-effect tool then needs explicit approval for the rest of the turn. Halo hash-pins every MCP tool definition (rug-pull defense) and treats annotations from untrusted servers as untrusted, as the spec requires. (H for the sources, M for the design)
7. **Graph storage:** use **one SQLite database through GRDB.swift 7.12.1 (2026-11-30)**, with FTS5 (available in Apple's system SQLite; verified locally). Graph tables are ordinary SQL tables. Embeddings are Float16 BLOBs, searched brute-force in memory with Accelerate, with MRL truncation for the first stage. Graph traversal and Personalized PageRank run on an in-memory adjacency cache. No graph database: Kuzu is archived, Graphiti dropped it, and mem0 v2 removed graph stores entirely. (H for the facts, M for the design)
8. **Graph model:** a temporal property graph inspired by Graphiti/Zep. **Episodes** (provenance), **entities**, and **facts** with bi-temporal validity (`valid_from/valid_to` plus `recorded_at/invalidated_at`). Facts are invalidated, never deleted. Cheap co-occurrence edges need no LLM. All user edits are authoritative and logged. (M)
9. **Ingestion:** run in stages so retrieval works **before** any LLM extraction happens. Order: chunk + FTS + embed, then NER/gazetteer candidates, then one grammar-constrained LLM extraction per window, then entity resolution with an ambiguity band sent to a review inbox, then rule-based temporal invalidation for single-valued predicates. Heavy work waits until the Mac is idle or on AC power. (M)
10. **Retrieval:** hybrid. BM25 (FTS5) plus vectors plus graph expansion (2 hops plus Personalized PageRank from query entities), fused with RRF (k=60). Then recency, salience and pin priors, an optional cross-encoder rerank, MMR, and a cited context block of about 1.5k to 2.5k tokens. (M)
11. **Embeddings:** **EmbeddingGemma 2** (2026-09-14, Apache-2.0, 768-d with MRL down to 128-d, 8K context) through `MLXEmbedders`. Alternative: Qwen3-Embedding-0.6B (2025-06-03, Apache-2.0). Optional reranker through `MLXRerankers` (bge-reranker-v2-m3). (H)
12. **Graph UI:** use Grape's `ForceSimulation` module (MIT; last release 1.1.0 on 2025-01-17, low maintenance) for layout, with a custom SwiftUI `Canvas` renderer for ego graphs and community overviews. Switch to Metal only if more than about 2k nodes must be visible. (H for the facts, L for the performance thresholds)

---

## Part A: Agent with tools

### A1. What changed in 2025 to 2026 (relevant landscape)

| Item | State on 2026-11-30 | Date | Conf. |
|---|---|---|---|
| MCP spec | Latest stable revision is **2026-07-28**: stateless protocol, no `initialize` handshake, no `Mcp-Session-Id`, new `server/discover`, Multi Round-Trip Requests (MRTR) replace server-initiated requests, required `resultType`. Roots, Sampling and Logging are **deprecated**, as are Dynamic Client Registration and HTTP+SSE. | released 2026-07-28 | H ([changelog](https://modelcontextprotocol.io/specification/2026-07-28/changelog), [GitHub release](https://github.com/modelcontextprotocol/modelcontextprotocol/releases/tag/2026-07-28)) |
| Previous MCP spec | 2025-11-25 (tasks, icons, elicitation URL mode, auth updates) | 2025-11-25 | H |
| MCP Swift SDK | Latest tag **0.12.1** implements 2025-11-25, including OAuth 2.1 client flows. **1.0.0** (both protocol eras, conformance 100%, interop with the Go, Python and TS SDKs) is a draft PR on `rel/1.0.0`. | 0.12.1: 2026-05-07; 1.0 PR: 2026-11-25 | H ([releases](https://github.com/modelcontextprotocol/swift-sdk/releases), [PR #372](https://github.com/modelcontextprotocol/swift-sdk/pull/372)) |
| mlx-swift-lm | **3.33.0**: tool-call parsers for about 15 dialects, strict schema validation, cross-dialect recovery policy, `MLXGuidedGeneration` (XGrammar), `MLXEmbedders`, `MLXRerankers`, and `MLXFoundationModels` (needs the macOS 27 SDK). | 2026-11-17 | H ([repo](https://github.com/ml-explore/mlx-swift-lm), [release](https://github.com/ml-explore/mlx-swift-lm/releases/tag/3.33.0)) |
| Apple Foundation Models | WWDC26 added a public `LanguageModel` / `LanguageModelExecutor` protocol so third-party models (including MLX models) can plug into `LanguageModelSession` (tools, guided generation). macOS 27 only; the framework is being open-sourced. | WWDC26 (June 2026) | H ([session 339](https://developer.apple.com/videos/play/wwdc2026/339/)) |
| Apple on-device model | 4096-token context per session. TN3193 advises **3 to 5 tools** at most. | TN3193; macOS 26.4 added `contextSize` | M ([TN3193](https://developer.apple.com/documentation/technotes/tn3193-managing-the-on-device-foundation-model-s-context-window), [forum](https://developer.apple.com/forums/thread/833642)) |
| llama.cpp | Now uses semver (**v1.1.0**, 2026-11-26): token-aware chat parsing and "named tool choice". GBNF/JSON-schema grammars are long established. | 2026-11-26 | H ([release](https://github.com/ggml-org/llama.cpp/releases/tag/v1.1.0)) |

Implication: Halo talks to a mixed population of MCP servers. Most servers in the wild still speak 2025-06-18 or 2025-11-25, and newer ones speak 2026-07-28. The 1.0 SDK handles this by trying `server/discover` first and falling back to `initialize` (PR #372). Until 1.0 is tagged, 0.12.1 covers the servers people actually run today. (M)

### A2. MCP Swift SDK as a client

Facts (H, from the [README](https://github.com/modelcontextprotocol/swift-sdk) and the source at tag 0.12.1):

- Swift 6.1+ (Xcode 16.3+); macOS 13+. License: Apache-2.0, with legacy MIT portions still being relicensed.
- Client transports: `StdioTransport(input:output:)` takes file descriptors. **You launch the server `Process` yourself** and pass it the pipes; the SDK has no process supervisor. `HTTPClientTransport(endpoint:configuration:streaming:sseInitializationTimeout:authorizer:requestModifier:)` implements Streamable HTTP with SSE on Apple platforms. Use `requestModifier` to add config `headers`.
- Auth: OAuth 2.1 with PKCE, RFC 9728/8414 discovery, Client ID Metadata Documents, DCR fallback and refresh. It is opt-in through `OAuthAuthorizer`.
- Client features: tools (list/call, content types text/image/audio/resource/resourceLink), resources, prompts, completions, sampling handler, elicitation handler (form and URL), roots, progress, cancellation, strict vs non-strict configuration.
- On `main`, not yet tagged: many reliability fixes, such as "Restore stdio descriptor flags on disconnect" (2026-10-31) and the NetworkTransport socket leak fix. This is one more reason to take 1.0.0 once it is tagged.

**Recommendation (M):**

```swift
// Halo-owned abstraction so the SDK version can change without touching the agent.
protocol MCPConnection: Sendable {
    var serverID: String { get }
    func listTools() async throws -> [MCPToolDescriptor]          // name, description, inputSchema, annotations
    func callTool(_ name: String, arguments: [String: JSONValue],
                  timeout: Duration) async throws -> MCPToolResult
    func close() async
}

actor MCPHost {
    // One connection per enabled server. Lazy start (on first use or at login, per server setting),
    // exponential-backoff restart, a per-server stderr ring buffer for the "Logs" UI, and a health state.
}
```

Stdio lifecycle details that the SDK leaves to Halo (M):

- **PATH:** GUI apps get launchd's minimal `PATH`, so `npx`/`uvx`/`docker` are not found ("spawn npx ENOENT", a very common MCP failure; see [dbt docs](https://docs.getdbt.com/faqs/dbt-mcp/troubleshooting/mcp-troubleshoot-uvx), [DEV write-up](https://dev.to/clarkbw--/launchds-minimal-path-breaks-mcp-servers-uv-command-not-found-18me)). Resolve it once per launch by running the user's `$SHELL -l -c 'printf "__P__%s__P__" "$PATH"'` and parsing between the markers (a login shell can print banners). Cache the result and let the user override it in settings. If `command` is a bare name, resolve it against that `PATH`, show the resolved absolute path in the UI, and merge the resolved `PATH` into the child's `env`, because `npx` itself needs `node` on `PATH`.
- **Shutdown:** follow the stdio shutdown order from the 2025-11-25 lifecycle: close the child's stdin, wait, then `SIGTERM`, then `SIGKILL`. `npx` spawns `node` as a grandchild, so start the server in its **own process group** (`posix_spawnattr_setpgroup`) and signal the group (`kill(-pgid, ...)`). That avoids orphaned servers after a crash or quit. (M; Foundation's `Process` does not expose pgid, so use `posix_spawn` directly or a small helper.)
- **stderr:** capture it into a ring buffer per server. Stdio servers log there, as Claude Desktop's `mcp-server-NAME.log` files show ([docs](https://modelcontextprotocol.io/docs/develop/connect-local-servers)).
- **Name collisions:** tool names are only unique within one server, and the spec says clients **SHOULD** disambiguate with a server prefix and **SHOULD NOT** rely on `serverInfo.name` ([tools spec](https://modelcontextprotocol.io/specification/2026-07-28/server/tools)). Expose tools to the model as `<serverKey>__<tool>`, where `serverKey` is the user's config key, sanitized to `[A-Za-z0-9_-]` and capped at 64 characters for chat-template compatibility.
- **Deprecated features:** do not implement Roots or Sampling for new work; they are deprecated in 2026-07-28 ([deprecated registry](https://modelcontextprotocol.io/specification/2026-07-28/deprecated)). **Do** implement elicitation (forms), since servers use it to ask the user for input. Under 2026-07-28 it arrives as `input_required` results (MRTR), which the 1.0 SDK abstracts.

### A3. Sandboxing and distribution consequences

- **Child processes always inherit an App Sandbox parent's sandbox**, including `/bin/sh`, and they get only the parent's static entitlements ([Apple DTS: Resolving App Sandbox Inheritance Problems](https://developer.apple.com/forums/thread/706390)). (H) A sandboxed Halo could not let `npx` servers read arbitrary folders or reach arbitrary hosts. The dictation features (Accessibility, synthetic key events, global hotkeys) push the same way. **Halo should be distributed outside the Mac App Store as a Developer ID app with Hardened Runtime and notarization.** (M; the final call belongs to the distribution report.)
- Hardened Runtime still needs TCC usage strings and the matching resource-access entitlements for Calendar, Reminders, Contacts and Apple Events. (M)
- **Optional per-server sandbox:** Anthropic's open-source **`sandbox-runtime` (srt)**, Apache-2.0, wraps processes, explicitly including local MCP servers, using `sandbox-exec` (Seatbelt) on macOS plus a filtering network proxy ([repo](https://github.com/anthropic-experimental/sandbox-runtime)). VS Code's MCP config has `sandboxEnabled` with `filesystem.allowWrite` and `network.allowedDomains` for stdio servers on macOS ([VS Code MCP config reference](https://code.visualstudio.com/docs/agents/reference/mcp-configuration)). Halo can generate a Seatbelt profile per server: read-only home, write only to granted folders, network deny or allowlist, launched as `/usr/bin/sandbox-exec -p <profile> <cmd>`. Caveat: `sandbox-exec` is marked **DEPRECATED** in its man page (verified locally), but it still ships and these major tools depend on it. Offer it as "Run in sandbox (recommended for untrusted servers)", not as a guarantee. (H for the facts, M for the plan)
- Heavier isolation: Apple's `container` tool (Apache-2.0, **1.7.1** on 2026-11-06) runs Linux containers on macOS ([repo](https://github.com/apple/container)). It suits docker-style servers; it is a power-user option, not a default. (H for the facts, L for fit)

### A4. Config format (compatible with Claude Desktop)

Ground truth (H):

- Claude Desktop: `~/Library/Application Support/Claude/claude_desktop_config.json`, `{"mcpServers": {"name": {"command", "args", "env"}}}`. Its docs recommend absolute paths and pinned package versions ([MCP docs](https://modelcontextprotocol.io/docs/develop/connect-local-servers)). Remote servers in that file are unreliable; the recommended route is the Connectors UI ([community reports](https://github.com/anthropics/claude-code/issues/37286), M).
- Claude Code `.mcp.json`: the same `mcpServers` key. No `type` means stdio; `"type": "http"` (alias `"streamable-http"`) with `url` and `headers`; `"type": "sse"` is legacy; `${VAR}` and `${VAR:-default}` expansion; a per-server `timeout` in ms ([Claude Code MCP docs](https://code.claude.com/docs/en/mcp)).
- LM Studio (MCP host since 0.3.17) uses Cursor's notation: `mcpServers` with `url` and `headers` for remote servers. Its docs warn that servers built for cloud models can flood a local model's context ([LM Studio docs](https://lmstudio.ai/docs/app/mcp)).
- VS Code: top-level `servers` with explicit `type` (`stdio`, `http`, `sse`), `inputs` and `${input:id}` prompts, `envFile`, `cwd`. VS Code now calls this format legacy and points new setups to `mcpServers` ([reference](https://code.visualstudio.com/docs/agents/reference/mcp-configuration)).

**Halo's `~/Library/Application Support/Halo/mcp.json` (M):**

```json
{
  "mcpServers": {
    "filesystem": {
      "command": "npx",
      "args": ["-y", "@modelcontextprotocol/server-filesystem@2.4.1", "/Users/me/Documents/Notes"]
    },
    "my-remote": {
      "type": "http",
      "url": "https://example.com/mcp",
      "headers": { "Authorization": "Bearer ${keychain:my-remote-token}" }
    }
  }
}
```

Parsing rules:

| Input | Interpretation |
|---|---|
| `command` present | stdio. `args`, `env` and `cwd` are optional. |
| `url` with `type` of `http`, `streamable-http` or missing | Streamable HTTP |
| `type: "sse"` | Try Streamable HTTP first and fall back to legacy SSE only if needed. Mark the server "legacy". |
| `${VAR}`, `${VAR:-default}` | Expand from Halo's env, which includes the login-shell env. |
| `${keychain:NAME}` (Halo extension) | Read from the Keychain at launch. Never stored in the JSON. |
| `${input:id}` (VS Code import) | Prompt once, then store in the Keychain. |
| Top-level `servers` | VS Code import path, mapped to `mcpServers`. |

Halo-only state (enabled flag, approval policy per tool, sandbox profile, trust level, pinned tool-definition hashes, start mode) lives in SQLite, keyed by server key. The JSON then stays copy-paste compatible with Claude Desktop, Cursor and LM Studio. "Import from Claude Desktop" reads the file above, moves literal secrets found in `env`/`headers` into the Keychain (with consent), and rewrites them as `${keychain:...}` references. Watch `mcp.json` with a file presenter and hot-reload changes.

Discovery (optional, later phase): the official MCP Registry ([repo](https://github.com/modelcontextprotocol/registry), v1.8.21 on 2026-11-27) and `.mcpb` bundles ([repo](https://github.com/modelcontextprotocol/mcpb), v2.1.2 on 2025-12-04, low recent activity). (H for the facts)

### A5. Built-in tools Halo should ship

All built-ins are registered in the same `ToolRegistry` as MCP tools. They can be served by an **in-process MCP server over `InMemoryTransport`**, so the agent, the policy engine, logging and the UI see exactly one tool abstraction (M). Keep descriptions to one short sentence each; TN3193 makes the same point for Apple's small model.

| Tool | What it does | Implementation | Risk tier | Default |
|---|---|---|---|---|
| `search_memory(query, kinds?, since?, until?, limit?)` | Hybrid retrieval over chunks, facts and entities, with citations (B7) | GRDB + vector index + graph | T0 read-local | Allow |
| `get_entity(name_or_id)` | Entity card: summary, aliases, top active facts, recent mentions | SQL | T0 | Allow |
| `graph_neighbors(entity, predicate?, depth<=2, as_of?)` | Typed neighborhood, optionally as of a date | recursive CTE / cache | T0 | Allow |
| `timeline(entity_or_query, since, until)` | Facts and episodes in time order | SQL | T0 | Allow |
| `search_meetings(query, since?, participants?)`, `get_meeting(id, parts)` | Transcript, summary, decisions, action items | meeting module | T0 | Allow |
| `search_notes(query)`, `read_note(id)` | Notes | notes module | T0 | Allow |
| `list_action_items(status?, assignee?, due_before?)` | Next steps | meeting module | T0 | Allow |
| `create_note(title, body, folder?)`, `append_to_note(id, text)` | Write notes | notes module | T2 write-local, reversible | Ask first time, then "always" is allowed |
| `update_action_item(id, status/due/assignee)` | Edit next steps | meeting module | T2 | Ask first time |
| `remember(statement, about?)` / `forget(fact_id)` | Explicit memory write or invalidate | graph | T2 (`forget` is T3) | Ask |
| `calendar_list(range)` | Read events | EventKit `requestFullAccessToEvents` (macOS 14+), `NSCalendarsFullAccessUsageDescription` ([Apple](https://developer.apple.com/documentation/eventkit/accessing-the-event-store), [TN3152](https://developer.apple.com/documentation/technotes/tn3152-migrating-to-the-latest-calendar-access-levels)) | T1 read-sensitive | Allow after TCC consent |
| `calendar_create(title, start, end, notes?, calendar?)` | Create event | EventKit (write-only access is enough if Halo never reads) | T2; **T3 if it has invitees** | Ask, preview card |
| `reminders_list`, `reminders_create(title, due?, list?)` | Reminders | EventKit `requestFullAccessToReminders`, `NSRemindersFullAccessUsageDescription` (forum reports of flakiness on 14.x: [thread](https://developer.apple.com/forums/thread/745752)) | T1 / T2 | Ask on create |
| `clipboard_read`, `clipboard_write(text)` | Pasteboard | `NSPasteboard` | T1 (the clipboard often holds secrets) / T2 | Ask / Allow |
| `insert_text(text)` | Type or paste into the focused field of the frontmost app | Reuse the dictation insertion engine. Refuse when `IsSecureEventInputEnabled()`. | **T3 external effect** | Ask every time unless the user invoked "act in app" mode from the floating bar |
| `current_context()` | Frontmost app, window title, selected text (AX), current meeting | AX + app state | T1 | Allow (selected text is shown in the approval UI the first time) |
| `list_shortcuts()`, `run_shortcut(name, input?)` | Apple Shortcuts | `/usr/bin/shortcuts list` / `run <name> --input-path --output-path`; exit code 0 or 1; a shortcut that prompts blocks the CLI ([Apple guide](https://support.apple.com/guide/shortcuts-mac/apd455c82f02/mac), [man page](https://keith.github.io/xcode-man-pages/shortcuts.1.html)) | **T3** (a shortcut can do anything) | Ask every time; the user can allowlist specific shortcuts |
| `open_item(url_or_id)` | Open a URL, note or meeting | `NSWorkspace` | T2 | Allow for internal items, ask for external URLs |
| `web_fetch(url)` | GET a page and return readable text (size-capped) | `URLSession` | **T4 network egress, untrusted input** | **Off by default** (local-first). When enabled: ask, domain allowlist, taints the turn. |

Tiers: T0 read local Halo data; T1 read sensitive OS data; T2 local, reversible write; T3 external or irreversible effect; T4 network egress. MCP tools default to **T3 / ask**. A tool drops to T1 only if the user marked the server **trusted** **and** its annotations say `readOnlyHint: true, openWorldHint: false`. The 2026-07-28 tools spec says clients **MUST** treat annotations as untrusted unless they come from trusted servers ([tools spec](https://modelcontextprotocol.io/specification/2026-07-28/server/tools)); note `destructiveHint` defaults to true and `openWorldHint` defaults to true. (H for the spec, M for the tiering)

### A6. Agent runtime for small local models

#### Backends

| Backend | Tool calling | Constrained decoding | OS | Use in Halo |
|---|---|---|---|---|
| `mlx-swift-lm` 3.33.0 `MLXLMCommon` | `UserInput(tools:)`, `Generation.toolCall`, `ToolCallProcessor` with dialects `.json`, `.qwen35`, `.xmlFunction`, `.gemma4`, `.glm4`, `.mistral`, `.llama3`, `.gptOSS` (Harmony), `.lfm2`, `.miniCPM5`, `.kimiK2`, `.minimaxM2` and more. Format is resolved from config, then registry, then `tool_parser_type`, then the chat template. `toolCallPolicy: .init(validation: .strict)` rejects undeclared tools and schema violations as `RejectedToolCall` with a human-readable `detail` ([tool-calling reference](https://github.com/ml-explore/mlx-swift-lm/blob/main/skills/mlx-swift-lm/references/tool-calling.md)). | `MLXGuidedGeneration` (vendored XGrammar): `GrammarConstraint(jsonSchema:)`, `(ebnf:)`, `(structuralTag:)`; `GuidedGenerationLoop.run`. A cold compile can block for "hundreds of milliseconds", so run it off the main actor and pre-warm ([README](https://github.com/ml-explore/mlx-swift-lm/blob/main/Libraries/MLXGuidedGeneration/README.md)). | macOS 14+ | **Primary** (H) |
| `MLXFoundationModels` | Swift `Tool`s through `LanguageModelSession` | `@Generable` is grammar-constrained automatically | **macOS 27 SDK** | Later migration path once Halo's minimum OS is 27 (H) |
| Apple `SystemLanguageModel` | `Tool` protocol | `@Generable` | macOS 26 | Not for the agent (4096-token context, 3 to 5 tools); maybe for tiny tasks. (M) |
| llama.cpp (GGUF) | template-based parsing, named tool choice (v1.1.0) | GBNF / JSON schema | any | Only if the LLM report adds a GGUF path so that "any HF model" includes GGUF. Same agent loop behind a `ChatBackend` protocol. (M) |

#### ReAct vs native tool calls

- **Native tool calls are the default.** Current open models are post-trained on their own tool dialect, and `mlx-swift-lm` already parses those dialects. Text ReAct ("Thought / Action / Observation") was designed for models without that training and costs extra tokens per step. (M)
- **Do not force the entire output into JSON.** "Let Me Speak Freely?" (Tam et al., EMNLP 2024 Industry, [arXiv 2408.02442](https://arxiv.org/abs/2408.02442)) found that stricter format constraints, JSON mode most of all, degrade reasoning, while constraints help on narrow classification-style outputs. (M) XGrammar **structural tags** fit this exactly: generation is unconstrained until a trigger such as `<tool_call>` appears, and from there the arguments must match the union of the offered tool schemas. `GrammarConstraint(structuralTag:)` exists in 3.33.0 (H). Whether it can be combined with `ChatSession` streaming, or needs Halo's own loop around `GuidedGenerationLoop`, still needs a spike (L).
- **ReAct fallback:** for a user-chosen HF model with no tool template, use a ReAct prompt plus an EBNF grammar that forces `Action: <tool_name>` (an enum) and `Action Input: <json matching schema>`. (M)

#### Loop design

```text
runTurn(userMessage):
  memoryCtx = memory.autoContext(userMessage, budgetTokens: 1500)        // B7; often avoids a tool call entirely
  tools     = router.select(userMessage, memoryCtx, max: 8)             // core built-ins + top-k MCP tools by
                                                                        // embedding similarity + servers the user @-mentioned
  msgs      = [system(shortPrompt, now, userProfile), compactedHistory..., user(userMessage + memoryCtx)]
  tainted   = false; repairs = 0
  for step in 1...8:                                                    // maxSteps (setting)
     out = llm.generate(msgs, tools, constraint: .structuralTag(tools), maxTokens: 1024, reuseKVCache: true)
     if out.rejected.nonEmpty:                                          // undeclared tool / invalid args (strict policy)
         repairs += 1; if repairs > 2 { return fail("Could not form a valid tool call") }
         msgs += [assistant(out.raw), toolError(out.rejected.detail)]; continue
     if out.toolCalls.isEmpty: return stream(out.text)
     for call in out.toolCalls:                                         // run read-only calls in parallel, others in order
         if loopDetector.repeatCount(call) >= 2: msgs += note("Already called with same args; use the result"); continue
         decision = policy.decide(call, tainted)                        // A7
         if decision == .ask: decision = await ui.approve(call, timeout: 60s)   // default deny on timeout
         if decision.denied: msgs += toolResult(call, "User denied this action."); continue
         result = try await withTimeout(call.tool.timeout) { registry.execute(call) }   // 15 s default, 30 s for web/MCP
         result = sanitize(truncate(result, maxTokens: 1500, pagingHint: true))
         if registry.isUntrustedSource(call): tainted = true            // web_fetch, openWorld MCP, external docs
         audit.log(call, decision, result)
         msgs += [assistantToolCall(call), toolResult(call, result)]
  return partial("Stopped after 8 steps", summaryOfActions)
```

#### Reliability tricks for small models (M unless noted)

1. **Few tools per turn.** RAG-MCP ([arXiv 2505.03275](https://arxiv.org/abs/2505.03275), May 2025) reports retrieval-based tool selection raised selection accuracy from 13.62% to 43.13% and cut prompt tokens by more than 50% (H for the numbers as reported; single paper). "Less is More" ([arXiv 2411.15399](https://arxiv.org/abs/2411.15399), DATE 2025) reports faster, more accurate calls on edge devices when the tool set is narrowed dynamically. Apple's TN3193 says 3 to 5 tools for its 3B model. Halo: about 5 core built-ins always present, plus up to 3 to 5 routed MCP tools. Tool descriptions are embedded once into the `embedding` table (`owner_type='tool'`).
2. **Strict validation with error feedback** (`RejectedToolCall.detail`, for example "arguments.limit must be an integer"), at most 2 repairs. (H for the API)
3. **Conservative cross-dialect recovery** (`ToolCallRecoveryPolicy.conservative`): only structurally complete calls with an explicit marker, never inside `<think>` or code fences. A missed call is better than a false execution. (H)
4. **Pre-inject memory context** so simple questions are answered without any tool call.
5. **Truncate and page tool outputs.** MCP servers written for cloud models return huge payloads (LM Studio warns about this).
6. **Loop detection and step cap.** A wall-clock budget per turn (60 s), per-tool timeouts, and a visible "Stop" button.
7. **Thinking control.** For hybrid-reasoning models, enable thinking for multi-step requests and disable it for quick ones; strip reasoning spans from history (3.33.0 surfaces `Generation.reasoning`). (H for the API)
8. **KV-cache reuse across steps,** so each step only prefills the new tool result. (M; check the exact API in a spike.)
9. **Prefer flat schemas.** Use primitive or enum arguments for built-ins and avoid nested objects. Strict validation does not check `pattern` or `$ref` (H), so do not rely on them.
10. **One LLM instance, scheduled.** The same LLM serves summarization, extraction and the agent (the product brief says "a second local LLM"). Put it behind an actor with priorities: interactive agent above meeting summary above background graph extraction.

#### Which model class (defer exact picks to the LLM report)

Self-reported BFCL-V4 scores collected on llm-stats ([page](https://llm-stats.com/benchmarks/bfcl-v4)) put Qwen3.5-27B at 0.685, 9B at 0.661 and **4B at 0.503**. Treat them as indicative only: they are vendor-reported, Epoch AI rates BFCL v4 as "flawed" ([review](https://epoch.ai/benchmarks/berkeley-function-calling-leaderboard/review)), and v3 and v4 scores are not comparable (L). Practical guidance: do not rely on 4B-and-under models for multi-step tool use. On a 48 GB M4 Max, a model with about 4B active parameters (for example **Gemma 4 26B-A4B**, Apache-2.0, released 2026-03-11, [HF](https://huggingface.co/google/gemma-4-26B-A4B-it)) or a dense 9B to 27B model (**Qwen3.5-9B**, 2026-02-27; **Qwen3.8-27B**, 2026-08-05, both Apache-2.0) is the realistic agent class. All have MLX parsers in 3.33.0 (`.gemma4`, `.qwen35`, and `qwen3_8` model support). (H for the dates and licenses, L for suitability until Halo's own eval runs; see spike S2.)

### A7. Permission and approval UX

The spec's baseline: "there SHOULD always be a human in the loop with the ability to deny tool invocations". Clients SHOULD show which tools are exposed, show clear indicators when tools run, ask for confirmation, show tool inputs before calling, validate results, set timeouts and keep an audit log ([tools spec](https://modelcontextprotocol.io/specification/2026-07-28/server/tools)). (H)

Lessons from Claude Desktop issue reports (M, [examples](https://claudeissues.com/issue/48550-bug-permission-prompt-defaults-to-always-allow-instead-of-allow-once-dangerous-u), [persistence](https://claudeissues.com/issue/56954-bug-connector-tool-permissions-always-allow-reset-to-default-after-every-claude), [session scope](https://claudeissues.com/issue/48479-feature-add-allow-for-session-permission-option-to-claude-code-desktop)):

- "Allow once" must be the default button, never "Always allow".
- Policies must persist across app updates.
- A "for this conversation" scope is needed.
- A server with about 80 tools needs bulk, server-level policy.

Halo design (M):

- **Three-state policy per tool:** Allow / Ask / Block, plus a server-level default and a session-scoped grant. Every row shows its tier and the reason for its default.
- **Approval card** (main window, and a compact form in the floating bar): tool and server name, a one-line human summary, the **full arguments** (editable form generated from the schema), and highlighting of anything that would leave the machine (URL, recipient, pasted text).
  - Buttons: **Allow once (Return)**, Deny (Escape), "Allow for this conversation", and, behind a disclosure, "Always allow this tool".
  - The card is keyboard-first, because Halo is hotkey-driven.
- **Per-call indicators:** a live timeline of tool calls in the chat and in the floating bar, with expandable inputs and outputs and the elapsed time.
- **Global controls:** an "Agent tools" kill switch in the menu bar and floating bar, and an "Offline mode" switch that blocks HTTP MCP servers and `web_fetch` at the transport layer.
- **Audit log** (SQLite, `tool_call_log`): time, tool, server, arguments, decision, who decided, result hash and size, duration, taint flag. Viewable and exportable.
- **First-run consent per server:** show every tool's full description and schema (hidden text is a real attack vector; see A8) and the exact command line. For stdio servers, also show "This server runs as you and can access everything you can".

### A8. Safety model

1. **Lethal trifecta / Rule of Two.** Willison's lethal trifecta (2025-06-16) is private data plus untrusted content plus external communication; the advice is to cut one leg ([post](https://simonwillison.net/2025/Jun/16/the-lethal-trifecta/)). Meta's "Agents Rule of Two" (about 2025-10-31) says a session should have at most two of: processing untrusted input, access to sensitive data, and the ability to change state or communicate externally ([Meta AI blog](https://ai.meta.com/blog/practical-ai-agent-security/), [Willison commentary](https://simonwillison.net/2025/Nov/2/new-prompt-injection-papers/)). (H) Halo always has private data (the memory graph), so (M):
   - Untrusted sources: `web_fetch`, MCP tools that are open-world or not trusted, and imported external documents. Meeting transcripts include other people's speech, so treat transcript text as data and never as instructions.
   - Once any untrusted result enters a turn, set `tainted = true`. From then on, **every T3/T4 tool needs explicit approval** for the rest of the turn, even if "Always allow" is set, and the approval card shows a warning banner ("This request follows content from example.com").
   - The strongest form is CaMeL-style planning/data separation (Debenedetti et al., Google DeepMind, [arXiv 2503.18813](https://arxiv.org/abs/2503.18813)), where the privileged planner never sees untrusted data. It is research-grade; note it for later. (H for the paper, L for feasibility on small local models)
2. **Tool poisoning and rug pulls.** Malicious instructions hidden in tool descriptions, and definitions that change after approval, were documented by Invariant Labs in April 2025 ([notification](https://invariantlabs.ai/blog/mcp-security-notification), [Willison summary](https://simonwillison.net/2025/Apr/9/mcp-prompt-injection/)). A rug-pull flaw in Cursor was assigned CVE-2025-54136 (M). Halo:
   - Stores `sha256(name + description + inputSchema + annotations)` per tool at approval time.
   - On any change: disable the tool, show a diff, and require re-approval.
   - Strips invisible and control Unicode from descriptions and caps them at about 1,000 characters.
   - Never puts MCP *resource* contents into the system prompt.
3. **Server process risk.** A stdio server is arbitrary code running as the user. Offer the Seatbelt wrapper (A3), recommend pinned versions (as the MCP docs do), and show the resolved absolute command.
4. **Secrets.** Keychain only. Redact `Authorization` headers and env values in logs and in the UI.
5. **Dictation privacy boundary.** The agent and the memory graph must never ingest text typed or dictated into secure fields. Support per-app exclusion lists and a floating-bar "incognito" toggle that pauses memory ingestion (see open question Q1).
6. **`insert_text` guard.** Only into the focused, non-secure field. Re-verify the frontmost app between approval and insertion, so focus changing to another app means no insertion.
7. **Exposing Halo as an MCP server** (so Claude Desktop can query the user's graph): useful later, but it exports the most sensitive data Halo has. Make it opt-in, read-only, and scoped per tool. (M)

---

## Part B: Adaptive context graph

### B1. What the state of the art does, and what Halo should borrow

| System | Core idea | License, latest | Borrow | Avoid |
|---|---|---|---|---|
| **Graphiti / Zep** ([repo](https://github.com/getzep/graphiti), [paper arXiv 2501.13956](https://arxiv.org/abs/2501.13956), 2025-01-20) | Episodes (raw input, non-lossy) produce entities and facts. **Bi-temporal edges**: `t_valid/t_invalid` (world) plus `t'_created/t'_expired` (system). Contradicted facts are **invalidated, not deleted**. Entity resolution is embedding (1024-d) plus full-text candidates, then an LLM decision. Entity extraction uses the current message plus the last n=4 messages. Communities use **label propagation** (incremental). Retrieval: cosine + BM25 + BFS, reranked by RRF / MMR / episode-mentions / node-distance / cross-encoder. | Apache-2.0; graphiti-core **0.32.1** (2026-11-24) removed the Kuzu driver and added an embedded "Relate" driver | Bi-temporal facts, provenance, hybrid search plus rerankers, incremental communities | A Python service and a graph DB; several LLM calls per episode. README: works best with Structured Output and is "particularly problematic when using smaller models" |
| Zep paper results (vendor) | LongMemEval with gpt-4o: **71.2%** vs 60.2% full-context; latency 2.58 s vs 28.9 s; **1.6k vs 115k** context tokens. DMR 94.8% vs MemGPT 93.4%. | n/a | Evidence that a small, well-retrieved context beats dumping everything (L to M: vendor paper) | |
| **mem0** ([repo](https://github.com/mem0ai/mem0), [paper arXiv 2504.19413](https://arxiv.org/abs/2504.19413), 2025-04-28) | Paper: extract candidate facts (m=10 recent messages), compare with the top s=10 similar memories, and let the LLM choose ADD/UPDATE/DELETE/NOOP. The Mem0g graph variant marks obsolete edges invalid. **v2.0.0 (2026-04-16): single-pass ADD-only extraction, hash dedupe, hybrid retrieval (semantic + BM25 + entity boost), entity linking in a parallel collection; graph memory and about 4,000 lines of graph-driver code removed** ([release](https://github.com/mem0ai/mem0/releases/tag/v2.0.0)). | Apache-2.0; Python SDK **2.2.1** (2026-09-25) | The v2 lesson: cheap extraction plus entity-boosted hybrid retrieval beats elaborate LLM diffing on cost and latency | Per-memory UPDATE/DELETE LLM passes on a local model |
| **Microsoft GraphRAG** ([docs](https://microsoft.github.io/graphrag/)) | LLM extracts entities, relations and claims. Hierarchical **Leiden** communities with community reports. Global / Local / DRIFT / Basic search. | MIT; **3.3.0** (2026-10-08) | Community summaries for "what are the themes across my meetings" questions (later phase) | Heavy up-front indexing cost; designed for static corpora |
| **LazyGraphRAG** ([MSR blog](https://www.microsoft.com/en-us/research/blog/lazygraphrag-setting-a-new-standard-for-quality-and-cost/), Nov 2024) | No up-front summarization: index cost equal to vector RAG and 0.1% of GraphRAG; LLM work deferred to query time | n/a | Do the expensive summarization lazily, only for what is queried or viewed | |
| **HippoRAG 2** ([arXiv 2502.14802](https://arxiv.org/abs/2502.14802), ICML 2025) | OpenIE KG plus passage nodes; **Personalized PageRank** seeded by query-matched nodes; +7% on associative memory tasks over a strong embedding baseline | MIT ([repo](https://github.com/OSU-NLP-Group/HippoRAG)) | PPR over the local subgraph as the graph signal in retrieval | |
| **LightRAG** ([repo](https://github.com/HKUDS/LightRAG)) | Dual-level (entity / theme) graph plus vector retrieval | MIT; **1.5.8** (2026-11-23) | Keyword-level vs entity-level query routing | |
| **Cognee** ([repo](https://github.com/topoteretes/cognee)) | remember / recall / improve / forget; **local extraction with GLiNER** when no LLM is configured; ontologies | Apache-2.0; **1.6.11** (2026-11-26) | A small NER model for cheap, high-volume entity extraction; a user-feedback "improve" loop | Postgres graph store (its README calls it a demo) |
| GLiNER / **GLiNER2** ([repo](https://github.com/fastino-ai/GLiNER2)) | Small (about 200M) zero-shot NER, relation extraction and structured extraction | Apache-2.0; GLiNER2 **2.2.0** (2026-11-20) | Optional phase-2 extractor (would need CoreML or ONNX conversion; no MLX Swift port found) | |
| **Letta** (MemGPT) | Agent-managed memory blocks; "sleep-time compute" background consolidation | Apache-2.0; 0.16.8 (2026-05-14) | Idle-time consolidation jobs | |
| Basic Memory | Markdown-file knowledge graph via MCP | **AGPL-3.0**, 1.0.0 (2026-10-29) | Study only; do not copy code | |
| **Kuzu** (embedded graph DB) | Archived | archived 2025-10-10 ([repo](https://github.com/kuzudb/kuzu)) | n/a | Do not depend on it |

The pattern in 2026 (M): practitioners have moved away from "vector vs graph" toward **hybrid retrieval with entity linking**. Both of the biggest open-source memory projects shed graph-database dependencies this year (mem0 v2 removed them; Graphiti dropped Kuzu). Benchmark claims in this area are mostly vendor-reported and often conflict ([example vendor-only vector claim, arXiv 2604.22085](https://arxiv.org/abs/2604.22085)), so Halo should run its own small eval (spike S4) and not chase leaderboards. (L for the numbers)

### B2. Design principles for Halo's graph

1. **Retrieval must work before extraction.** Chunk, FTS-index and embed immediately with no LLM. Graph extraction is an enrichment that may lag by minutes or hours.
2. **Spend local-LLM tokens sparingly.** One grammar-constrained extraction call per window. Deterministic code handles everything it can: dedupe, single-valued-predicate invalidation, co-occurrence, decay.
3. **Provenance on everything.** Every entity, fact and summary traces back to episodes and chunks, which the UI shows as citations.
4. **Time is first-class.** Facts carry world-time validity and system-time recording. Invalidate, never delete (except on user request).
5. **The user is authoritative.** User edits are locked against automation, logged, undoable, and become rules: aliases, "not the same" pairs, suppressions.
6. **One store.** SQLite (WAL) next to the notes and meetings tables, for transactional consistency and simple backup. Use in-memory caches for vectors and adjacency.

### B3. Swift storage options

Verified locally (H): Apple's SDK `sqlite3.h` is **SQLite 3.51.0**. `/usr/bin/sqlite3 pragma compile_options` lists **ENABLE_FTS5**, ENABLE_RTREE, ENABLE_MATH_FUNCTIONS and **OMIT_LOAD_EXTENSION**. The SDK header marks `sqlite3_auto_extension` as `API_DEPRECATED("Process-global auto extensions are not supported on Apple platforms", macos(10.10, 10.10))`. So with system SQLite you cannot `load_extension()` a vector extension or auto-register it globally. A statically linked extension would have to be initialized on each connection, for example by calling `sqlite3_vec_init(db, ...)` from GRDB's `prepareDatabase`. **I tried to verify that path with a compile-and-run test, but the sandbox permission system blocked it, so it remains unverified (L)**. GRDB's documented alternative is a [custom SQLite build](https://github.com/groue/GRDB.swift/blob/master/Documentation/CustomSQLiteBuilds.md) that bundles the amalgamation with extensions compiled in. (H that the path exists; M on effort)

| Option | Status / version | Pros | Cons | Verdict |
|---|---|---|---|---|
| **GRDB.swift** | MIT, **7.12.1** (2026-11-30); Swift 6.1+; macOS 10.15+ ([repo](https://github.com/groue/GRDB.swift)) | Mature; raw SQL; FTS5 API with `FTS5Pattern` (safe query building); `ValueObservation` for SwiftUI; `DatabasePool` concurrent reads; migrations | You write SQL and the schema yourself | **Use** (H) |
| SQLiteData (Point-Free) | MIT, **1.13.0** (2026-11-09), built on GRDB ([repo](https://github.com/pointfreeco/sqlite-data)) | SwiftData-like `@Table` / `@FetchAll`; CloudKit sync (not needed) | Extra macro layer; FTS and graph queries end up in raw SQL anyway | Optional for app-level models; not needed for the graph |
| SwiftData / Core Data | Apple | Easy model layer | No FTS5, no recursive CTEs, poor bulk performance, opaque schema | **Avoid** for the graph |
| sqlite-vec | Apache-2.0; stable **v0.1.9** (2026-03-31); **v0.1.10-alpha.4** (2026-05-18) adds DiskANN/IVF/rescore ANN; revived with Mozilla support ([release notes](https://github.com/asg017/sqlite-vec/releases/tag/v0.1.7)) | SQL-native KNN, metadata/partition columns | Pre-1.0; ANN is alpha; registration on system SQLite unverified (above) | Optional later; not needed at personal scale |
| SQLiteVec (Swift wrapper) | MIT, 0.0.16 (2026-11-06), 50 stars | Wraps sqlite-vec with a bundled SQLite | Tiny project; its own SQLite build conflicts with GRDB's | Avoid |
| sqliteai/sqlite-vector | GitHub reports Apache-2.0; **1.2.0** (2026-11-01) | Quantized vectors | Needs extension loading (blocked on system SQLite) | Avoid unless Halo uses a custom SQLite build |
| **USearch** (HNSW) | Apache-2.0; **v2.26.6** (2026-10-25) has a usable `swift-tools-version:6.0` manifest. **`main` is mid-transition to v3.0.0-rc with `swift-tools-version:6.4` and placeholder checksums** (checked 2026-11-30). | Fast HNSW, f16/i8, mmap | Extra C++ dependency; must pin a 2.x tag | Only if vectors exceed about 1M |
| ObjectBox Swift | Apache-2.0; 5.3.0 (2026-05-19), 6.0.0-rc (2026-11-24) | Built-in HNSW | Separate DB engine, no FTS5, second source of truth | Avoid |
| VecturaKit | MIT; 6.3.1 (2026-11-28) | Swift-native vector store | Small project; overlaps with what GRDB plus Accelerate does | Avoid |
| **Brute-force in memory (Accelerate)** | n/a | Zero dependencies; exact results; trivial to keep consistent with SQLite | O(n·d) per query | **Use** (see sizing) |

**Vector sizing (L, engineering estimate; verify in spike S3):**

- 100k chunks at 768-d f16 is about 154 MB on disk, which is fine.
- In memory, keep an **MRL-truncated 256-d** first-stage index (EmbeddingGemma 2 supports 128/256/512/768 truncation). 100k × 256 × 2 bytes is about 51 MB, and one matrix-vector product is about 25.6M multiply-adds: low single-digit milliseconds on the CPU with BLAS.
- Rescore the top 200 against the full 768-d vectors read from SQLite.
- Personal data (years of meetings and notes) is unlikely to exceed a few hundred thousand chunks, so ANN indexes are optional.

### B4. Embeddings and rerankers

| Model | Date | License | Dim / context | Halo use | Conf. |
|---|---|---|---|---|---|
| **EmbeddingGemma 2** (`google/embeddinggemma-2`; MLX `mlx-community/embeddinggemma-2-bf16`) | 2026-09-14 | Apache-2.0 (not gated) | 768-d, MRL 128/256/512; 8K context; multimodal (740M total, 270M text tower) | **Default** text embedder, in `EmbedderRegistry.embeddinggemma2` (3.33.0) | H ([HF card](https://huggingface.co/google/embeddinggemma-2)) |
| Qwen3-Embedding-0.6B (`mlx-community/Qwen3-Embedding-0.6B-4bit-DWQ`) | 2025-06-03 | Apache-2.0 | 1024-d (MRL) | Alternative, strong multilingual | H (registry), M (dims) |
| LFM2.5-Embedding-350M / LFM2.5-ColBERT-350M | 2026-05 | "other" (Liquid license) | n/a | Check the license before use | M |
| bge-m3, nomic-embed v1.5 | 2024 | MIT / Apache | 1024 / 768 | Fallbacks | H (registry) |
| Apple `NLContextualEmbedding` | macOS 14+ | OS | n/a | Zero-download fallback before models are fetched | M |
| Reranker: bge-reranker-v2-m3 (`EmbedderRegistry.bge_reranker_v2_m3`, `MLXRerankers`) or Qwen3-Reranker-0.6B (2025-05-29, Apache-2.0) | n/a | n/a | cross-encoder | Optional stage-4 rerank of the top 30 to 40 | H (registry entry), M (quality) |

The `embedding` table stores `model_id`. Changing the embedder starts a background re-embed job, and queries use only vectors from the active model. (M)

### B5. Concrete schema (GRDB migrations, SQLite)

Times are Unix seconds (REAL). `entity` and `fact` are the graph. `episode` and `chunk` are provenance and retrieval units. Other modules own `meeting`, `note`, `dictation` and `action_item`; the graph references them by `(source_type, source_id)` or `(ref_table, ref_id)`.

```sql
-- Provenance: one row per ingested unit (a dictation, a meeting summary or transcript, a note revision)
CREATE TABLE episode (
  id INTEGER PRIMARY KEY,
  source_type TEXT NOT NULL CHECK (source_type IN ('dictation','meeting','meeting_summary','note','agent','user')),
  source_id TEXT NOT NULL,
  source_rev INTEGER NOT NULL DEFAULT 0,
  occurred_at REAL NOT NULL,          -- world-time anchor (meeting start, note edit time)
  ingested_at REAL NOT NULL,          -- system time
  app_bundle_id TEXT,                 -- dictation target app, for privacy filters
  title TEXT,
  text_hash TEXT NOT NULL,            -- idempotent re-ingest
  state TEXT NOT NULL DEFAULT 'pending' CHECK (state IN ('pending','indexed','extracted','failed','skipped')),
  extractor_version TEXT,             -- "<model id>|<prompt version>" for selective re-extraction
  UNIQUE (source_type, source_id, source_rev)
);

CREATE TABLE chunk (
  id INTEGER PRIMARY KEY,
  episode_id INTEGER NOT NULL REFERENCES episode(id) ON DELETE CASCADE,
  ord INTEGER NOT NULL,
  text TEXT NOT NULL,
  speaker TEXT, start_ms INTEGER, end_ms INTEGER,   -- transcript alignment
  occurred_at REAL NOT NULL
);
CREATE INDEX chunk_episode ON chunk(episode_id, ord);
CREATE VIRTUAL TABLE chunk_fts USING fts5(text, content='chunk', content_rowid='id',
  tokenize='porter unicode61 remove_diacritics 2');

CREATE TABLE entity (
  id INTEGER PRIMARY KEY,
  type TEXT NOT NULL,                 -- person|org|project|topic|place|event|product|document|task|custom:<name>
  name TEXT NOT NULL,
  norm_name TEXT NOT NULL,            -- casefold + strip diacritics + collapse whitespace + strip honorifics
  summary TEXT,
  attributes TEXT,                    -- JSON: email, role, url, contact identifier...
  ref_table TEXT, ref_id TEXT,        -- link to an app object (action_item, CNContact id, ...)
  first_seen_at REAL NOT NULL, last_seen_at REAL NOT NULL,
  mention_count INTEGER NOT NULL DEFAULT 0,
  access_count INTEGER NOT NULL DEFAULT 0, last_accessed_at REAL,
  salience REAL NOT NULL DEFAULT 0,   -- cached; recomputed by consolidation (B8)
  origin TEXT NOT NULL DEFAULT 'auto' CHECK (origin IN ('auto','user','agent')),
  pinned INTEGER NOT NULL DEFAULT 0,
  locked INTEGER NOT NULL DEFAULT 0,  -- automation may not change name/summary/type
  hidden INTEGER NOT NULL DEFAULT 0,  -- archived from default views and auto-context, still searchable
  merged_into INTEGER REFERENCES entity(id),   -- tombstone after a merge (keeps old ids resolvable)
  created_at REAL NOT NULL, updated_at REAL NOT NULL
);
CREATE INDEX entity_norm ON entity(norm_name) WHERE merged_into IS NULL;
CREATE INDEX entity_type_salience ON entity(type, salience DESC) WHERE merged_into IS NULL;

CREATE TABLE entity_alias (
  entity_id INTEGER NOT NULL REFERENCES entity(id) ON DELETE CASCADE,
  alias TEXT NOT NULL, norm_alias TEXT NOT NULL,
  source TEXT NOT NULL DEFAULT 'auto',          -- auto|user|contacts
  PRIMARY KEY (entity_id, norm_alias)
) WITHOUT ROWID;
CREATE INDEX alias_norm ON entity_alias(norm_alias);
-- Fuzzy and substring name lookup (typos, partial names); the trigram tokenizer has shipped since SQLite 3.34
CREATE VIRTUAL TABLE entity_name_fts USING fts5(entity_id UNINDEXED, name_or_alias, tokenize='trigram');
CREATE VIRTUAL TABLE entity_fts USING fts5(entity_id UNINDEXED, name, summary,
  tokenize='porter unicode61 remove_diacritics 2');

CREATE TABLE mention (
  id INTEGER PRIMARY KEY,
  entity_id INTEGER NOT NULL REFERENCES entity(id) ON DELETE CASCADE,
  episode_id INTEGER NOT NULL REFERENCES episode(id) ON DELETE CASCADE,
  chunk_id INTEGER REFERENCES chunk(id) ON DELETE CASCADE,
  surface TEXT NOT NULL, start_off INTEGER, end_off INTEGER,
  confidence REAL NOT NULL DEFAULT 1.0,
  occurred_at REAL NOT NULL           -- denormalized for decay math
);
CREATE INDEX mention_entity ON mention(entity_id, occurred_at);
CREATE INDEX mention_chunk ON mention(chunk_id);

CREATE TABLE fact (
  id INTEGER PRIMARY KEY,
  src_id INTEGER NOT NULL REFERENCES entity(id),
  predicate TEXT NOT NULL,            -- controlled vocabulary (B6), e.g. WORKS_AT, OWNS, DUE_ON, DECIDED
  dst_id INTEGER REFERENCES entity(id),   -- NULL for attribute facts
  value TEXT,                         -- literal for attribute facts (ISO date, amount, status)
  statement TEXT NOT NULL,            -- natural-language sentence shown to users and to the LLM
  valid_from REAL, valid_to REAL,     -- world time; NULL = unknown or open
  recorded_at REAL NOT NULL,          -- system time
  invalidated_at REAL,                -- system time of invalidation (Graphiti t'_expired)
  invalidated_by INTEGER REFERENCES fact(id),
  invalidation_reason TEXT CHECK (invalidation_reason IN ('contradicted','user','expired','merged')),
  confidence REAL NOT NULL DEFAULT 0.7,
  support_count INTEGER NOT NULL DEFAULT 1,
  origin TEXT NOT NULL DEFAULT 'auto', pinned INTEGER NOT NULL DEFAULT 0, locked INTEGER NOT NULL DEFAULT 0,
  CHECK (dst_id IS NOT NULL OR value IS NOT NULL)
);
CREATE INDEX fact_src_active ON fact(src_id, predicate) WHERE invalidated_at IS NULL;
CREATE INDEX fact_dst_active ON fact(dst_id) WHERE invalidated_at IS NULL;
CREATE TABLE fact_source (
  fact_id INTEGER NOT NULL REFERENCES fact(id) ON DELETE CASCADE,
  episode_id INTEGER NOT NULL REFERENCES episode(id) ON DELETE CASCADE,
  chunk_id INTEGER REFERENCES chunk(id) ON DELETE SET NULL,
  PRIMARY KEY (fact_id, episode_id)
) WITHOUT ROWID;
CREATE VIRTUAL TABLE fact_fts USING fts5(statement, content='fact', content_rowid='id',
  tokenize='porter unicode61 remove_diacritics 2');

-- Cheap, LLM-free association edges (same chunk or same meeting); a_id < b_id
CREATE TABLE cooccur (
  a_id INTEGER NOT NULL REFERENCES entity(id) ON DELETE CASCADE,
  b_id INTEGER NOT NULL REFERENCES entity(id) ON DELETE CASCADE,
  weight REAL NOT NULL, last_at REAL NOT NULL,
  PRIMARY KEY (a_id, b_id)
) WITHOUT ROWID;

-- Vectors for every retrievable kind, keyed by model so the embedder can be swapped
CREATE TABLE embedding (
  owner_type TEXT NOT NULL CHECK (owner_type IN ('chunk','entity','fact','community','tool')),
  owner_id INTEGER NOT NULL,
  model_id TEXT NOT NULL,
  dim INTEGER NOT NULL,
  vec BLOB NOT NULL,                  -- little-endian Float16, L2-normalized
  PRIMARY KEY (owner_type, owner_id, model_id)
) WITHOUT ROWID;

-- Phase 3: incremental label-propagation communities (Graphiti approach)
CREATE TABLE community (id INTEGER PRIMARY KEY, label TEXT, summary TEXT, member_count INTEGER, updated_at REAL);
CREATE TABLE community_member (
  community_id INTEGER NOT NULL REFERENCES community(id) ON DELETE CASCADE,
  entity_id INTEGER NOT NULL REFERENCES entity(id) ON DELETE CASCADE,
  PRIMARY KEY (community_id, entity_id)
) WITHOUT ROWID;

-- User authority: these rules beat every automated step
CREATE TABLE distinct_pair (a_id INTEGER NOT NULL, b_id INTEGER NOT NULL, PRIMARY KEY (a_id, b_id)) WITHOUT ROWID;
CREATE TABLE suppression (norm_name TEXT NOT NULL, type TEXT NOT NULL, PRIMARY KEY (norm_name, type)) WITHOUT ROWID;
CREATE TABLE graph_event (            -- audit + undo log for user, agent and pipeline changes
  id INTEGER PRIMARY KEY, at REAL NOT NULL,
  actor TEXT NOT NULL CHECK (actor IN ('user','agent','pipeline')),
  kind TEXT NOT NULL,                 -- merge|split|rename|pin|invalidate|delete|create|summary_update...
  payload TEXT NOT NULL, undo TEXT
);
CREATE TABLE review_item (            -- "inbox" of low-confidence merges and facts for the user
  id INTEGER PRIMARY KEY, kind TEXT NOT NULL, payload TEXT NOT NULL, score REAL, created_at REAL NOT NULL,
  resolved_at REAL, resolution TEXT
);
CREATE TABLE ingest_job (
  id INTEGER PRIMARY KEY,
  episode_id INTEGER NOT NULL REFERENCES episode(id) ON DELETE CASCADE,
  stage TEXT NOT NULL,                -- index|ner|extract|resolve|summarize
  status TEXT NOT NULL DEFAULT 'queued', attempts INTEGER NOT NULL DEFAULT 0,
  priority INTEGER NOT NULL DEFAULT 0, not_before REAL, last_error TEXT
);
```

External-content FTS tables (`chunk_fts`, `fact_fts`) are kept in sync with triggers or GRDB's `synchronize(withTable:)`. Agent and user text must go through `FTS5Pattern` (or quoted-token sanitization) before reaching `MATCH`, because raw LLM text breaks FTS5 query syntax. (M)

### B6. Ingestion pipeline

Triggers:

- A meeting is finalized (transcript plus the summarizer's structured output).
- A note is saved (debounced 30 s; only changed paragraphs are re-chunked).
- A dictation is committed, subject to the privacy policy (Q1).
- The agent calls `remember`.
- The user edits something.

**Stage 1, index (immediate, no LLM).**
- Chunking: transcripts by speaker turns merged to about 200 to 400 tokens with one turn of overlap; notes by heading or paragraph; dictations whole.
- Insert the `episode` and `chunk` rows and update FTS in the same transaction.
- Embed chunks in batches through MLXEmbedders on a background actor.

**Stage 2, candidates (immediate, no LLM).**
- Gazetteer match of existing entity names and aliases against the chunk text (FTS lookup or Aho-Corasick over `norm_alias`).
- Apple `NLTagger` `.nameType` (person / place / organization).
- `NSDataDetector` for dates, links and addresses; regex for emails and @handles.
- Meeting participants (from calendar or speaker labels) and, if the user enables it, Contacts as a person gazetteer.
- Write `mention` rows for exact gazetteer hits right away, and update `cooccur` weights. That alone yields a useful association graph with zero LLM cost. (M)

**Stage 3, extraction (background; idle or on AC power; one call per window of about 1.5k tokens).**
- **Reuse the meeting summarizer's structured output** (participants, decisions, action items with owner and due date) as high-precision facts: `ASSIGNED_TO`, `DUE_ON`, `DECIDED`, `ATTENDED`. That is nearly free, because the summary is produced anyway.
- For the raw text, prompt the LLM with: the window, the episode date, the participants, and **up to 30 candidate entities with ids** from stage 2 plus vector neighbors, so the model links to ids instead of inventing new names. Decode under **`GrammarConstraint(jsonSchema:)`**. Graphiti's README warns that small models produce bad schemas without structured output; constrained decoding removes that failure mode. (M)

Extraction schema (enums keep a small model on rails):

```json
{
  "type": "object",
  "properties": {
    "entities": { "type": "array", "maxItems": 15, "items": { "type": "object", "properties": {
        "ref":  { "type": "string", "description": "existing id like E123, or NEW1, NEW2..." },
        "name": { "type": "string" },
        "type": { "enum": ["person","org","project","topic","place","event","product","document","task","other"] },
        "summary_delta": { "type": "string", "maxLength": 200 } },
      "required": ["ref","name","type"] } },
    "facts": { "type": "array", "maxItems": 20, "items": { "type": "object", "properties": {
        "src": { "type": "string" },
        "predicate": { "enum": ["WORKS_AT","HAS_ROLE","MEMBER_OF","REPORTS_TO","OWNS","ASSIGNED_TO","DUE_ON",
                                 "DECIDED","PREFERS","USES","PART_OF","LOCATED_IN","SCHEDULED_FOR","STATUS",
                                 "BLOCKED_BY","DEPENDS_ON","MET_WITH","MENTIONED","RELATED_TO"] },
        "dst": { "type": "string" },
        "value": { "type": "string" },
        "statement": { "type": "string", "maxLength": 240 },
        "valid_from": { "type": "string", "description": "ISO date if stated or implied, else empty" },
        "valid_to": { "type": "string" },
        "confidence": { "enum": ["low","medium","high"] } },
      "required": ["src","predicate","statement","confidence"] } }
  },
  "required": ["entities","facts"]
}
```

- Relative dates ("next Friday") are resolved against `episode.occurred_at` in Swift with `NSDataDetector`, not by the LLM. (M)
- Single pass by default. A two-pass mode (entities first, then facts) is a quality switch to evaluate in S4; Graphiti uses separate passes plus a "reflexion" step. (M)
- Users can add custom entity types with attributes (Graphiti supports custom types). Custom types extend the enum dynamically per user. (M)

**Stage 4, entity resolution (deterministic first, LLM only in the ambiguity band).**

```text
for each extracted entity x (ref NEW*):
  if suppression(norm(x.name), x.type): drop
  exact = entity where norm_name == norm(x.name) or alias == norm(x.name), same type, not merged
  if exact and not distinct_pair(exact, x): link; add alias if surface differs; continue
  cands = entity_name_fts trigram hits(x.name, 10) ∪ knn(entity name+summary embeddings, 10), same or compatible type
  for c in cands: score(c) = 0.35*stringSim + 0.35*cosine + 0.20*contextOverlap + 0.10*typeAgreement
       stringSim      = max(JaroWinkler(norm names), tokenSetRatio, firstNameOrInitialsMatch)
       contextOverlap = Jaccard(co-occurring entities of c, entities in this episode) (+ same meeting participants)
  best = argmax score
  if best.score >= 0.85: merge into best
  elif best.score >= 0.60: LLM adjudication (tiny JSON {same: bool}) when idle; if still unsure -> review_item
  else: create new entity
special case: a single first name ("Dana") links to the most salient person with that first name among this
episode's participants or co-occurring entities; otherwise create a low-confidence entity and a review_item
```

Weights and thresholds are starting points to tune on S4 data (L). Merges set `merged_into`, re-point `mention`, `fact` and `cooccur` rows, union the aliases, log a `graph_event` with undo data, and never touch `locked` fields.

**Stage 5, facts and time (deterministic first).**
- An identical active fact `(src, predicate, dst/value)` exists: `support_count += 1`, add `fact_source`, and set `confidence = 1 - (1 - c_old)(1 - c_new)`.
- **Single-valued predicates** (`WORKS_AT`, `HAS_ROLE`, `REPORTS_TO`, `STATUS`, `DUE_ON`, `SCHEDULED_FOR`, `LOCATED_IN`) with an active fact that has a different object:
  - If the new fact's `valid_from` is at or after the old fact's `valid_from`, set the old fact's `valid_to = new.valid_from`, `invalidated_at = now`, `invalidated_by = new`, `reason = 'contradicted'`.
  - If the new information is older (for example, importing old notes), insert it as historical with `valid_to = old.valid_from`.
  - This is Graphiti's bi-temporal rule implemented without an LLM. (M)
- Multi-valued predicates: if the statement embedding has cosine > 0.92 with an active fact on the same `src`, treat it as a near-duplicate and merge.
- Possible semantic contradictions (for example "prefers email" vs "prefers Slack") are queued for an **idle-time LLM check** against the top 3 similar facts for the same entity pair, as Graphiti does at ingestion time. Running it in the background keeps ingestion cheap.

**Stage 6, summaries (lazy).** Entity summaries are regenerated only when an entity crosses a mention threshold, when the user opens its page, or during nightly consolidation. Lazy, LazyGraphRAG-style deferral keeps LLM time proportional to what is actually used. Locked summaries are never overwritten.

**Scheduling.** A `GraphIngestor` actor drains `ingest_job` with priorities. LLM stages run only when no interactive LLM work is pending, on AC power or above a battery threshold, and at nominal thermal state. Retries use exponential backoff. `extractor_version` lets Halo selectively re-extract after a model or prompt upgrade. Throughput depends on the LLM report's model choice: as an order of magnitude, about one minute of LLM time per hour of meeting at a window of about 1.5k tokens (L; measure in S4).

### B7. Retrieval algorithm (`search_memory` and auto-context)

```text
retrieve(q, opts) -> ContextPack
  // 0. Query analysis (no LLM)
  qa.entities  = gazetteer(q) ∪ NLTagger(q) resolved to entity ids
  qa.window    = NSDataDetector(q) relative to now ("last week", "in March")
  qa.history   = q mentions past or change words ("used to", "before", "previously") or qa.window lies in the past
  qv = embed(q)

  // 1. Candidate lists (run concurrently; DatabasePool readers + in-memory vector index)
  C1 = FTS5 bm25(chunk_fts, FTS5Pattern(q))      top 50
  C2 = vectorKNN(chunks, qv, stage1: 256-d MRL, rescore 768-d)  top 50
  F1 = FTS5 bm25(fact_fts, q) top 30;   F2 = vectorKNN(facts, qv) top 30
  E1 = FTS5(entity_fts, q) ∪ trigram(entity_name_fts, q) top 20;   E2 = vectorKNN(entities, qv) top 20

  // 2. Graph signal (HippoRAG-style PPR on a small local subgraph)
  seeds = qa.entities (weight 2) ∪ top-5 of RRF(E1, E2)
  sub   = kHop(seeds, hops: 2, maxNodes: 300, edges: active facts (weight = confidence) + cooccur (weight = log1p(w)))
  ppr   = personalizedPageRank(sub, restartTo: seeds, restartProb: 0.15 to 0.5 (tune), iterations: 20)
  F3 = facts in sub ranked by ppr[src] + ppr[dst]
  C3 = chunks ranked by sum of ppr[e] over mention(e, chunk)

  // 3. Fusion per kind: Reciprocal Rank Fusion, k = 60
  rrf(x) = sum over lists L containing x of 1 / (60 + rank_L(x))
  prior(x) = (1 + 0.3 * exp(-age(x) / tau_kind))      // tau: chunks 30 d, facts 180 d, entities via salience
           * (1 + 0.2 * salience(x))                   // B8
           * (x.pinned ? 1.5 : 1.0) * conf(x)
  if qa.window:  filter facts by overlap([valid_from, valid_to], window) and chunks by occurred_at in window;
                 drop the recency term
  if !qa.history: exclude facts with invalidated_at != NULL
  score(x) = rrf(x) * prior(x)

  // 4. Optional cross-encoder rerank (MLXRerankers) of the top 40 mixed candidates, then MMR (lambda 0.7)
  //    so several chunks from one meeting do not crowd out the rest

  // 5. Pack (budget 1500 to 2500 tokens; the Zep paper's ~1.6k-token average context is a useful reference)
  [Pinned facts] then [Facts: statement, (valid from to, or "no longer true since ..."), cite F123]
  then [Entity cards: name, type, 1-line summary, cite E45] then [Passages: source, date, speaker, snippet, cite C678]
  Reinforce: entities and facts that end up cited in the final answer get access_count += 1, last_accessed_at = now
```

Why each piece:

- **BM25** catches exact names, acronyms and jargon that embeddings blur.
- **Vectors** catch paraphrase.
- **PPR** catches multi-hop associations: "what did the person who owns the pricing deck say about Acme?"
- **RRF** (Cormack, Clarke and Buettcher, SIGIR 2009; k=60 is the standard constant) fuses rankings without score calibration.
- The **temporal filter and invalidation** answer "what is true now" vs "what was true then", Graphiti's key advantage.
- Graphiti uses the same component set: cosine, BM25 and BFS, plus RRF, MMR, node-distance and cross-encoder rerankers. (H for the components, M for Halo's parameters, L for exact constants)

Graph traversal: keep an **in-memory adjacency cache** (an actor rebuilt at launch and patched through a GRDB `TransactionObserver`). 10k entities and 50k facts is a few MB, and PPR over 300 nodes takes microseconds to milliseconds. A recursive CTE is the fallback for the SQL-only `graph_neighbors` tool:

```sql
WITH RECURSIVE hop(id, depth) AS (
  SELECT :seed, 0
  UNION
  SELECT CASE WHEN f.src_id = hop.id THEN f.dst_id ELSE f.src_id END, hop.depth + 1
  FROM fact f JOIN hop ON (f.src_id = hop.id OR f.dst_id = hop.id)
  WHERE f.invalidated_at IS NULL AND f.dst_id IS NOT NULL AND hop.depth < :maxDepth
)
SELECT DISTINCT id FROM hop LIMIT 300;
```

### B8. Decay, salience and "adaptive" behavior

- **Salience** (recomputed nightly and on demand):
  `salience(e) = ln(1 + mention_count) * exp(-(now - last_seen_at)/60d) + 0.5 * ln(1 + access_count) * exp(-(now - last_accessed_at)/30d)`, plus a large constant if pinned.
  - Alternative with better cognitive grounding: ACT-R base-level activation `B = ln(sum over mentions j of (t_now - t_j)^-0.5)`, computed from `mention.occurred_at`.
  - The Generative Agents retrieval score (recency with exponential decay 0.995 per hour, plus importance, plus relevance; Park et al. 2023, [arXiv 2304.03442](https://arxiv.org/abs/2304.03442)) is the same idea.
  - (M for the approach, L for the constants)
- **Never auto-delete.** Below a salience floor, unpinned auto entities become `hidden`: out of default views and auto-context, but still searchable. Facts whose `valid_to` has passed (for example a past due date) are marked `reason = 'expired'` and dropped from "now" queries.
- **Adaptive loops:**
  1. *Usage reinforcement:* what the agent and user actually use rises in rank.
  2. *Corrections become rules:* aliases, `distinct_pair` and `suppression` steer every later resolution.
  3. *Prompt adaptation:* the last N user corrections are added as few-shot examples to the extraction prompt. No fine-tuning needed; LoRA through mlx-swift-lm is possible later.
  4. *Vocabulary feedback:* high-salience entity names feed the dictation engine's custom vocabulary and post-correction. This is a cross-feature win; the ASR report should confirm how biasing works for the chosen model.
- **Sleep-time consolidation** (Letta's term; nightly or when idle on AC):
  - Merge suggestions; summary refresh for touched entities; the semantic-contradiction checks queued in stage 5.
  - Label-propagation community update (phase 3; label propagation is easy to implement in Swift and incremental, as in the Zep paper).
  - Salience recompute.
  - Re-embedding after a model swap.

### B9. User editing and pinning (UX requirements)

- **Entity page** (wiki-like): name, type, aliases, summary (editable, which locks it), active facts with sources, history (invalidated facts with "until" dates), mentions timeline, and related entities.
- **Actions:**
  - Rename and add alias.
  - **Merge** (multi-select). **Split**, which reassigns mentions using provenance.
  - Change type.
  - **Pin**: pinned items are always considered for auto-context and boosted.
  - **Lock**.
  - Hide.
  - Delete: tombstone plus `suppression` so the pipeline does not recreate the entity.
  - "Not the same as..." (`distinct_pair`).
  - Fact actions: edit, mark wrong (invalidated with reason `user`), set validity dates.
- **Review inbox:** possible duplicates (score 0.60 to 0.85), low-confidence facts, unresolved first names. Accept or reject decisions train the rules above.
- **Undo** for every graph change through `graph_event.undo`.
- **Transparency:** every agent answer shows the citations it used, and "Why do you think that?" opens the source chunk at its timestamp in the meeting player.

### B10. Graph visualization in SwiftUI

| Option | Facts | Fit |
|---|---|---|
| **Grape** ([repo](https://github.com/SwiftGraphs/Grape)) | MIT. Latest release **1.1.0 (2025-01-17)**, last commit 2025-05-19. Two modules: `Grape` (SwiftUI view, "may introduce breaking API changes") and **`ForceSimulation`** ("stable in terms of public API"; SIMD, KD-tree, link / many-body / center / collide / radial / position forces; 2D and N-D). README benchmark: 120 ticks of a 77-node, 254-edge graph in about 0.005 s on an M1 Max in a release build. **Debug builds are about 100x slower.** No Metal path is implemented. | **Use `ForceSimulation` for layout** (pin 1.1.0 or vendor it, since MIT allows that and maintenance is low). (H) |
| SwiftUI `Canvas` + `TimelineView(.animation)` | Immediate-mode drawing; full control over the high-tech look (glows, gradients, animated edges); hit-testing is manual | **Default renderer** for ego graphs (up to about 300 nodes) and community overviews (up to about 1 to 2k nodes) (L for the thresholds; measure in S5) |
| SpriteKit (`SpriteView`) | Scene graph with physics; `SKShapeNode` is slow at scale, so use textured sprites | A middle ground; not needed if Canvas performs well |
| Metal (`MTKView`, instanced quads and lines) | Highest ceiling; more code. Apple's new `ComputeGraph` API is macOS 27 only ([docs](https://developer.apple.com/documentation/computegraph)). | Only if Halo must show more than about 2k nodes smoothly |
| WKWebView + a WebGL graph library | Very scalable | Breaks the native feel; contradicts the brief. Not recommended. |

Recommended views (M):

1. **Ego graph** around the selected entity, 1 to 2 hops, edges colored by predicate, faded for invalidated facts.
2. **Overview** of collapsed community super-nodes with drill-down.
3. **Timeline** of an entity's facts with Swift Charts.
4. The **entity page** from B9.

Run the simulation on a background actor at a fixed tick rate, publish positions to the renderer, and freeze the layout once settled to save energy. Because of the 100x debug slowdown, test layout performance in Release builds.

### B11. Agent-facing graph API (tool contracts)

```text
search_memory(query: string, kinds?: ["fact","entity","passage"], since?: date, until?: date, limit?: int<=20)
  -> { items: [{ id: "F123"|"E45"|"C678", kind, text, date?, valid?: {from,to,current: bool}, source?: {type,id,title,at} }] }
get_entity(name_or_id: string) -> { id, name, type, aliases, summary, facts: [...top 15 active], recent_mentions: [...5] }
graph_neighbors(entity: string, predicate?: enum, depth?: 1|2, as_of?: date) -> { nodes: [...], edges: [...] }  // capped at 50
timeline(entity_or_query: string, since?: date, until?: date) -> { events: [{date, statement, source}] }
remember(statement: string, about?: [string]) -> { fact_ids }            // T2: ask
forget(fact_id: string, reason?: string) -> { ok }                       // T3: ask every time; invalidates, does not delete
```

Every result carries citation ids, and the system prompt tells the model to cite them. The UI turns citations into links.

---

## C. Risks, open questions and spikes

### Risks

| Risk | Impact | Mitigation |
|---|---|---|
| Swift SDK 1.0 lands with breaking changes from 0.12 | Rework of the MCP layer | `MCPConnection` abstraction; follow the 1.0 `docs/migration.md`. (H that breaking changes are documented in PR #372) |
| Small-model tool calling is unreliable | Agent feels broken | Router with 8 or fewer tools, strict validation and repair, structural-tag constraints, a built-in eval suite (S2), "agent" vs "quick" modes |
| Extraction quality from a local LLM is mediocre | Noisy graph | Retrieval does not depend on extraction; review inbox; summarizer outputs as a high-precision source; locks and suppressions |
| `sandbox-exec` is removed in a future macOS | Per-server sandbox breaks | Treat it as optional hardening; fall back to running unsandboxed with a warning, or to `container` |
| sqlite-vec on system SQLite does not work | Lose SQL-native KNN | Not on the critical path: brute force with Accelerate is the plan. Use a custom SQLite build only if needed. |
| Grape is unmaintained | Bugs in the layout engine | Use only `ForceSimulation` (small, stable API, MIT); vendor it if needed |
| Privacy: dictations into other apps end up in memory | Trust breach | Default policy decision (Q1); secure-input exclusion; per-app rules; incognito toggle |

### Open questions for the user

- **Q1.** Should dictations typed into *other* apps (email, Slack) be ingested into memory by default, only for allowlisted apps, or never (memory built only from meetings and notes)?
- **Q2.** Is "everything local" strict? Should HTTP MCP servers and `web_fetch` exist at all (opt-in, behind an Offline mode switch), or be compiled out?
- **Q3.** Distribution: confirm Developer ID only. The Mac App Store is incompatible with stdio MCP servers and most of the dictation features.
- **Q4.** Minimum macOS: 26 (current machine) or 27? macOS 27 unlocks `MLXFoundationModels` and the open `LanguageModel` protocol, so tools and guided generation come through Apple's API.
- **Q5.** May Halo read Contacts, and Calendar attendees, to resolve people? This greatly improves entity resolution and needs TCC consent.
- **Q6.** Should Halo later expose its memory as a (read-only) MCP server for other apps such as Claude Desktop?

### Spikes (each with a success criterion)

- **S1. MCP host.** A non-sandboxed SwiftUI app with SDK 0.12.1, and separately the `rel/1.0.0` branch, connects to (a) `server-filesystem` through `npx`, (b) a Python server through `uvx`, (c) a remote Streamable HTTP server with a bearer header.
  - Pass if: all three list and call tools after launch from Finder (PATH resolved); quitting Halo leaves **zero** orphan processes (`pgrep node` is empty); a Seatbelt-wrapped (a) cannot read `~/Desktop` when it is not granted.
- **S2. Tool-calling eval.** 30 scripted tasks over the built-ins (single calls, two-step chains, refusals, distractor tools) on 3 candidate models, with and without structural-tag constraints.
  - Pass if: a model reaches 90% or more valid calls and 75% or more task success, with median turn latency under 6 s on the M4 Max.
- **S3. Vector search.** Brute force with Accelerate (256-d MRL plus 768-d rescore) at 50k and 200k vectors vs sqlite-vec v0.1.9 statically linked and initialized per connection on system SQLite.
  - Pass if: brute-force p95 is under 15 ms at 200k. Separately, record whether `sqlite3_vec_init` works on system SQLite (this report could not verify it).
- **S4. Extraction quality.** 20 real transcripts and notes, hand-labeled entities and facts.
  - Pass if: entity F1 is 0.75 or more, fact precision is 0.7 or more, the duplicate-entity rate after resolution is under 5%, and LLM time is 90 s or less per hour of meeting.
- **S5. Graph view.** `ForceSimulation` plus a `Canvas` renderer at 200, 1k and 3k nodes.
  - Pass if: 60 fps while dragging at 1k nodes on the M4 Max, and acceptable behavior on a base M1 or M2.

---

## D. Key decisions to mirror in CLAUDE.md / README

(The project wants a CLAUDE.md and README that are always current. These lines are written to be copied verbatim.)

- MCP: `modelcontextprotocol/swift-sdk` pinned to 0.12.1 behind `MCPConnection`; upgrade to 1.0.0 when tagged (it adds the 2026-07-28 stateless spec).
- Config: `~/Library/Application Support/Halo/mcp.json`, `mcpServers` format (Claude Desktop / Claude Code / Cursor compatible); secrets as `${keychain:NAME}`; Halo policy stored in SQLite.
- App is non-sandboxed Developer ID with Hardened Runtime; stdio servers launched with the resolved login-shell PATH in their own process group; optional Seatbelt wrapper.
- Agent: native tool calls through mlx-swift-lm `ToolCallProcessor` (strict validation); XGrammar structural tags constrain only tool-call spans; 8 or fewer tools per turn, 8 or fewer steps, timeouts, loop detection; taint tracking for untrusted content.
- Tool tiers T0 to T4; MCP tools default to Ask; annotations trusted only for user-trusted servers; tool definitions hash-pinned.
- Memory: a single GRDB SQLite database; schema in `06-agent-graph.md` §B5; FTS5 plus Float16 embeddings (EmbeddingGemma 2) plus an in-memory vector index and adjacency cache; bi-temporal facts that are invalidated, never deleted; user edits authoritative.
- Retrieval: BM25 + vectors + 2-hop PPR, fused with RRF (k=60), then recency/salience/pin priors, optional rerank, cited context of 1.5k to 2.5k tokens.

---

## E. Sources (accessed 2026-11-30)

MCP and agents
- MCP Swift SDK repo and README: https://github.com/modelcontextprotocol/swift-sdk ; releases: https://github.com/modelcontextprotocol/swift-sdk/releases ; 1.0.0 PR: https://github.com/modelcontextprotocol/swift-sdk/pull/372
- MCP spec 2026-07-28 changelog: https://modelcontextprotocol.io/specification/2026-07-28/changelog ; deprecated registry: https://modelcontextprotocol.io/specification/2026-07-28/deprecated ; tools: https://modelcontextprotocol.io/specification/2026-07-28/server/tools ; release: https://github.com/modelcontextprotocol/modelcontextprotocol/releases/tag/2026-07-28
- Connect local servers (Claude Desktop config): https://modelcontextprotocol.io/docs/develop/connect-local-servers
- Claude Code MCP config: https://code.claude.com/docs/en/mcp
- VS Code MCP configuration reference: https://code.visualstudio.com/docs/agents/reference/mcp-configuration
- LM Studio MCP: https://lmstudio.ai/docs/app/mcp
- MCP Registry: https://github.com/modelcontextprotocol/registry ; MCPB: https://github.com/modelcontextprotocol/mcpb
- Apple DTS, sandbox inheritance: https://developer.apple.com/forums/thread/706390
- PATH issues for GUI-launched MCP servers: https://docs.getdbt.com/faqs/dbt-mcp/troubleshooting/mcp-troubleshoot-uvx ; https://dev.to/clarkbw--/launchds-minimal-path-breaks-mcp-servers-uv-command-not-found-18me
- Anthropic sandbox-runtime: https://github.com/anthropic-experimental/sandbox-runtime
- Apple container: https://github.com/apple/container
- mlx-swift-lm: https://github.com/ml-explore/mlx-swift-lm ; 3.33.0 notes: https://github.com/ml-explore/mlx-swift-lm/releases/tag/3.33.0 ; tool calling: https://github.com/ml-explore/mlx-swift-lm/blob/main/skills/mlx-swift-lm/references/tool-calling.md ; guided generation: https://github.com/ml-explore/mlx-swift-lm/blob/main/Libraries/MLXGuidedGeneration/README.md ; FoundationModels bridge: https://github.com/ml-explore/mlx-swift-lm/blob/main/Libraries/MLXFoundationModels/README.md
- WWDC26 session 339, Bring an LLM provider to the Foundation Models framework: https://developer.apple.com/videos/play/wwdc2026/339/
- TN3193 context window: https://developer.apple.com/documentation/technotes/tn3193-managing-the-on-device-foundation-model-s-context-window ; forum on limits: https://developer.apple.com/forums/thread/833642
- llama.cpp v1.1.0: https://github.com/ggml-org/llama.cpp/releases/tag/v1.1.0
- EventKit access: https://developer.apple.com/documentation/eventkit/accessing-the-event-store ; TN3152: https://developer.apple.com/documentation/technotes/tn3152-migrating-to-the-latest-calendar-access-levels ; Reminders forum: https://developer.apple.com/forums/thread/745752
- Shortcuts CLI: https://support.apple.com/guide/shortcuts-mac/apd455c82f02/mac ; man page: https://keith.github.io/xcode-man-pages/shortcuts.1.html
- RAG-MCP: https://arxiv.org/abs/2505.03275 ; Less is More: https://arxiv.org/abs/2411.15399 ; Let Me Speak Freely?: https://arxiv.org/abs/2408.02442
- BFCL v4 aggregations (self-reported): https://llm-stats.com/benchmarks/bfcl-v4 ; Epoch review: https://epoch.ai/benchmarks/berkeley-function-calling-leaderboard/review
- Models: https://huggingface.co/google/gemma-4-26B-A4B-it ; https://huggingface.co/Qwen/Qwen3.5-9B ; https://huggingface.co/Qwen/Qwen3.8-27B

Safety
- Lethal trifecta: https://simonwillison.net/2025/Jun/16/the-lethal-trifecta/
- Meta Agents Rule of Two: https://ai.meta.com/blog/practical-ai-agent-security/ ; commentary: https://simonwillison.net/2025/Nov/2/new-prompt-injection-papers/
- Invariant Labs tool poisoning: https://invariantlabs.ai/blog/mcp-security-notification ; summary: https://simonwillison.net/2025/Apr/9/mcp-prompt-injection/
- CaMeL: https://arxiv.org/abs/2503.18813
- Claude Desktop approval UX reports: https://claudeissues.com/issue/48550-bug-permission-prompt-defaults-to-always-allow-instead-of-allow-once-dangerous-u ; https://claudeissues.com/issue/56954-bug-connector-tool-permissions-always-allow-reset-to-default-after-every-claude ; https://claudeissues.com/issue/48479-feature-add-allow-for-session-permission-option-to-claude-code-desktop

Memory and graphs
- Graphiti: https://github.com/getzep/graphiti ; v0.32.1 notes: https://github.com/getzep/graphiti/releases/tag/v0.32.1 ; Zep paper: https://arxiv.org/abs/2501.13956
- mem0: https://github.com/mem0ai/mem0 ; v2.0.0 notes: https://github.com/mem0ai/mem0/releases/tag/v2.0.0 ; paper: https://arxiv.org/abs/2504.19413
- Cognee: https://github.com/topoteretes/cognee
- GraphRAG: https://microsoft.github.io/graphrag/ ; LazyGraphRAG: https://www.microsoft.com/en-us/research/blog/lazygraphrag-setting-a-new-standard-for-quality-and-cost/
- HippoRAG 2: https://arxiv.org/abs/2502.14802 ; LightRAG: https://github.com/HKUDS/LightRAG ; GLiNER2: https://github.com/fastino-ai/GLiNER2 ; Kuzu (archived): https://github.com/kuzudb/kuzu ; Basic Memory (AGPL): https://github.com/basicmachines-co/basic-memory
- Generative Agents: https://arxiv.org/abs/2304.03442
- Vendor-only memory benchmark example: https://arxiv.org/abs/2604.22085

Storage and visualization
- GRDB.swift: https://github.com/groue/GRDB.swift ; custom SQLite builds: https://github.com/groue/GRDB.swift/blob/master/Documentation/CustomSQLiteBuilds.md
- SQLiteData: https://github.com/pointfreeco/sqlite-data
- sqlite-vec: https://github.com/asg017/sqlite-vec ; v0.1.7 revival notes: https://github.com/asg017/sqlite-vec/releases/tag/v0.1.7
- USearch: https://github.com/unum-cloud/usearch ; ObjectBox Swift: https://github.com/objectbox/objectbox-swift ; VecturaKit: https://github.com/rryam/VecturaKit ; sqlite-vector: https://github.com/sqliteai/sqlite-vector
- EmbeddingGemma 2: https://huggingface.co/google/embeddinggemma-2 ; Qwen3-Embedding: https://huggingface.co/Qwen/Qwen3-Embedding-0.6B
- Grape: https://github.com/SwiftGraphs/Grape ; Apple ComputeGraph: https://developer.apple.com/documentation/computegraph
- Local verification: `/Library/Developer/CommandLineTools/SDKs/MacOSX.sdk/usr/include/sqlite3.h` (SQLite 3.51.0, `sqlite3_auto_extension` deprecated on Apple platforms); `sqlite3 :memory: "pragma compile_options;"` (ENABLE_FTS5, OMIT_LOAD_EXTENSION); `man sandbox-exec` (DEPRECATED).


---

## Independent verification

Adversarial re-check run on 2026-11-30 by a separate agent. Sources: the GitHub API through `gh` (releases, tags, PR timeline, file contents at the cited tags), modelcontextprotocol.io spec pages, Apple's documentation JSON and support pages, arXiv abstracts and HTML, Hugging Face model API, plus local checks on this machine (macOS 26.1, Xcode 26.0.1, Swift 6.2). The body above is unchanged; corrections are listed here only.

### Verdicts

| # | Claim (short) | Verdict | Evidence | Correction / note |
|---|---|---|---|---|
| 1 | MCP Swift SDK: latest release 0.12.1 (2026-05-07) implements 2025-11-25; 1.0.0 adds 2026-07-28 with fallback, is an open **draft** PR #372 (opened 2026-11-25), breaking changes from 0.12 | **Outdated (draft status only)** | `gh release list`: 0.12.1 published 2026-05-07T08:37Z, no newer tag. `Version.swift` at 0.12.1 lists 2025-11-25 as latest. PR #372 created 2026-11-25T11:25Z; its body says clients use `server/discover` and fall back to `initialize`, and `CHANGELOG.md` lists breaking changes from 0.12. ([releases](https://github.com/modelcontextprotocol/swift-sdk/releases), [PR #372](https://github.com/modelcontextprotocol/swift-sdk/pull/372)) | PR #372 is **not a draft**. The timeline shows `ready_for_review` at 2026-11-25T12:57Z, right after all 36 stacked parts (#336 to #371) merged into `rel/1.0.0`. Follow-up fixes are still landing on `rel/1.0.0` (the latest merge was 2026-11-30T18:39Z, and fix PRs #410 and #412 are open), so a 1.0.0 tag looks close but has no date. Also, `rel/1.0.0` raises the minimum to **macOS 15** (0.12.1 needs macOS 13) and keeps `swift-tools-version:6.1`. SwiftPM resolution of 0.12.1 succeeded locally (it pulls swift-nio, swift-log, swift-system and eventsource). (H) |
| 2 | Spec 2026-07-28 is stateless: no `initialize`, no `Mcp-Session-Id`, adds `server/discover`, MRTR replaces server-initiated requests; Roots, Sampling, Logging, DCR and HTTP+SSE deprecated | **Confirmed** | Changelog major changes 1, 2, 3, 7 and 8, plus the Deprecated section; the deprecated registry lists all five (plus `includeContext` values). GitHub release `2026-07-28` published 2026-07-28T16:47Z (an RC came out 2026-05-29). ([changelog](https://modelcontextprotocol.io/specification/2026-07-28/changelog), [registry](https://modelcontextprotocol.io/specification/2026-07-28/deprecated)) | Extra details that matter to Halo: `ping` and `logging/setLevel` are **removed** (not just deprecated), so health checks cannot use `ping`. SSE resumability is removed. The earliest removal of Roots, Sampling, Logging and DCR is the first revision on or after 2027-07-28. HTTP+SSE can be removed three months after SEP-2596 reaches Final. (H) |
| 3 | Children of an App Sandboxed app always inherit its sandbox; Finder/Dock-launched apps lack the shell PATH, so `npx`/`uvx` fail with ENOENT | **Confirmed** | Apple DTS (Quinn): "If a sandboxed process runs another program as a child process, that child process always inherits its sandbox from the parent." dbt docs list "spawn uvx ENOENT" and recommend absolute paths. Locally, `launchctl getenv PATH` is empty, so GUI apps get launchd's default PATH. ([DTS](https://developer.apple.com/forums/thread/706390), [dbt](https://docs.getdbt.com/faqs/dbt-mcp/troubleshooting/mcp-troubleshoot-uvx)) | Nuance: "always" applies to child processes. DTS notes that a program launched through `NSWorkspace` is not a child, but whether that program gets its own sandbox is implied there, not stated. That is not a way to run `npx` servers with pipes, so the report's conclusion holds. The PATH evidence is vendor docs plus many community reports, not an Apple document (M for the PATH half). |
| 4 | mlx-swift-lm 3.33.0 (2026-11-17): about 15 tool-call formats, strict schema validation with readable rejection reasons, grammar-constrained generation (JSON Schema, EBNF, structural tags) on macOS 14+; Foundation Models bridge needs the macOS 27 SDK | **Confirmed** | Release published 2026-11-17T22:43Z. `ToolCallFormat.swift` at the tag has **14** cases. `tool-calling.md` at the tag: strict policy yields `RejectedToolCall` (`undeclaredTool` / `invalidArguments`) with a `detail` such as "arguments.limit must be an integer". `MLXGuidedGeneration/README.md`: JSON Schema, EBNF, XGrammar structural tag, macOS 14 / iOS 17+. `MLXFoundationModels/README.md`: "Requires the macOS/iOS/visionOS 27.0 SDK." | Minor API corrections: strict validation is **opt-in**, because the default policy is `.permissive`. The EBNF initializer is `GrammarConstraint(tokenizer:grammar:rootRule:...)`, not `(ebnf:)`. Every initializer also takes a `GrammarTokenizer`. `pattern` and `$ref` make validation "uncertain" and never reject on their own (the report already notes this). **Toolchain blocker the report omits:** 3.33.0 requires `mlx-swift` `.upToNextMinor(from: "0.33.0")`, whose manifest is `swift-tools-version: 6.3;(experimentalCGen)`. This machine has Swift 6.2 (Xcode 26.0.1). See missed item M1. (H) |
| 5 | Small models lose accuracy with many tools; TN3193 says 3 to 5 tools; RAG-MCP 13.62% to 43.13% | **Confirmed, with a caveat** | TN3193 (Apple doc JSON): "Give the model a maximum of 3–5 tools to choose from." and "context window of 4096 tokens per language model session". RAG-MCP abstract: "43.13% vs 13.62% baseline", with prompt tokens cut by more than 50%. ([TN3193](https://developer.apple.com/documentation/technotes/tn3193-managing-the-on-device-foundation-model-s-context-window), [arXiv 2505.03275](https://arxiv.org/abs/2505.03275)) | RAG-MCP ran every trial on **qwen-max-0125**, a large cloud model, and the 13.62% baseline is "Blank Conditioning" (all MCP descriptions at once). It is a single preprint that shows tool-count degradation in general, not in small models. The small-model evidence is TN3193 (Apple's roughly 3B model) and "Less is More" ([arXiv 2411.15399](https://arxiv.org/abs/2411.15399)). (H for numbers, M for applicability) |
| 6 | Strict output formats (JSON mode most of all) reduce reasoning quality, so constrain only the tool-call part | **Confirmed as cited, but the finding is contested** | Tam et al. (arXiv 2408.02442, v3 2024-10-14, EMNLP 2024 Industry): "JSON-mode performs the worse in most case" on GSM8K, Last Letter and Shuffled Objects, while classification tasks improve. | dottxt's rebuttal "Say What You Mean" (Will Kurt, [blog](https://blog.dottxt.ai/say-what-you-mean.html), late 2024, undated page) re-ran the evals on Llama-3-8B-Instruct with matched prompts. Structured output scored **higher**: GSM8K 0.78 vs 0.77, Last Letter 0.77 vs 0.73, Shuffled Objects 0.44 vs 0.41. The rebuttal says the paper's JSON-mode prompt omitted the schema. A newer paper supports the report's design directly: "Thinking Before Constraining" ([arXiv 2601.07525](https://arxiv.org/abs/2601.07525), 2026-01-12, v2 2026-05-28) lets the model reason freely and turns the constraint on only after a trigger token, with up to 27% gains reported. The design (structural tags around tool calls only) stands; the justification should cite both sides. (M) |
| 7 | System SQLite in the macOS 26 SDK is 3.51.0 with FTS5, no extension loading, no auto-extensions; sqlite-vec needs per-connection init (unverified) or a custom build | **Confirmed (the per-connection part is still unverifiable)** | Local: both the CLT `MacOSX.sdk` and Xcode 26.0.1 `MacOSX.sdk` `sqlite3.h` define `SQLITE_VERSION "3.51.0"` (source id `2025-06-12 ... apl`, an Apple branch). `/usr/bin/sqlite3` reports 3.51.0 with `ENABLE_FTS5` and `OMIT_LOAD_EXTENSION`. `sqlite3_auto_extension` is `API_DEPRECATED("Process-global auto extensions are not supported on Apple platforms", macos(10.10, 10.10))`. | My compile-and-run test of `sqlite3_vec_init(db, ...)` (sqlite-vec v0.1.9, `-DSQLITE_CORE`, linked to system `libsqlite3`) was **also blocked** by the session's permission system, so that path stays unverified. Two facts not in the report: GRDB's CustomSQLiteBuilds doc says the technique "is not compatible with the Swift Package Manager" and builds **SQLite 3.47.2**, older than the system 3.51.0. GRDB 7.12.1's SPM manifest defines `SQLITE_ENABLE_FTS5`, so the FTS5 Swift API (`FTS5Pattern`) works with system SQLite, even though `FullTextSearch.md` still says a custom build is needed. (H) |
| 8 | mem0 v2.0.0 (2026-04-16) removed graph memory for single-pass extraction plus entity-boosted hybrid retrieval; Graphiti 0.32 removed Kuzu; Kuzu archived Oct 2025 | **Confirmed** | mem0 v2.0.0 published 2026-04-16T11:50Z: "Entity linking (replaces graph memory)", "~4,000 lines of graph driver code have been removed", single-pass ADD-only, semantic + BM25 + entity boost. Graphiti v0.32.1 (2026-11-24) carries the 0.32.0 notes: "Removed the Kuzu driver (#2151)"; there is no separate v0.32.0 GitHub release. Kuzu repo `archived: true`, last commit 2025-10-10, and the README says "We are archiving the KuzuDB project". | The GitHub API does not expose the exact archive date; October 2025 comes from the last push and the README notice (H). Latest mem0 Python SDK is v2.2.1 (2026-09-25). |
| 9 | Graphiti/Zep bi-temporal facts, invalidation not deletion, cosine + BM25 + graph traversal with reranking; LongMemEval gpt-4o + Zep 71.2% vs 60.2%, 1.6k vs 115k tokens | **Confirmed (vendor-authored)** | Zep paper (arXiv 2501.13956, 2025-01-20), Table 2 (LongMemEval_s): Zep gpt-4o 71.2%, 2.58 s, 1.6k tokens vs full-context 60.2%, 28.9 s, 115k. gpt-4o-mini: 63.8% vs 55.4%. Section 3.1: cosine, Okapi BM25 and breadth-first search; rerankers RRF, MMR, episode-mentions, node-distance and cross-encoder. Bi-temporal T / T' model and edge invalidation in Section 2.3. | The benchmark used gpt-4o-mini for graph construction and BGE-m3 for embedding and reranking, so the numbers do not transfer to a local 4B to 27B model. Treat as (M), vendor paper. |
| 10 | EmbeddingGemma 2 (2026-09-14, Apache-2.0, not gated): 768-d, MRL 512/256/128, 8K context; supported by mlx-swift-lm 3.33.0 along with Qwen3-Embedding-0.6B and a bge reranker | **Confirmed** | HF API: `google/embeddinggemma-2` createdAt 2026-09-14, `gated: false`, license apache-2.0. Card: 768-d native; MRL 128, 256, 512; 8,192-token context; 740M total, 270M text. `EmbedderRegistry` at 3.33.0 has `embeddinggemma2` (`mlx-community/embeddinggemma-2-bf16`, created 2026-10-06), `qwen3_embedding` (`mlx-community/Qwen3-Embedding-0.6B-4bit-DWQ`) and `bge_reranker_v2_m3`; `Libraries/MLXRerankers` exists. | The card says quality is "close to lossless down to 256 dimensions", and 128-d "degrades multimodal quality substantially". The report's 256-d first stage fits that. The report omits the **required task prompts** (see missed item M6). (H) |
| 11 | MCP tools spec: clients MUST treat annotations as untrusted unless from trusted servers, SHOULD keep a human able to deny, SHOULD show inputs; Invariant Labs (April 2025) tool poisoning and rug pulls | **Confirmed** | 2026-07-28 tools page: "clients **MUST** consider tool annotations to be untrusted unless they come from trusted servers"; "there **SHOULD** always be a human in the loop with the ability to deny tool invocations"; Security Considerations: "Show tool inputs to the user before calling the server". `schema.ts` (2026-07-28): `destructiveHint` default true. The Invariant post is dated 2025-04-01 and recommends visible tool descriptions plus pinning and hash-checking tool and server versions. | The same page now requires following the spec's **`$ref` resolution requirements** when validating tool inputs and outputs, and `inputSchema` may use any JSON Schema 2020-12 keyword (see missed item M5). (H) |
| 12 | Grape (MIT) last release 1.1.0 (2025-01-17); `ForceSimulation` API stable; no Metal; Debug about 100x slower | **Confirmed** | `gh release list`: 1.1.0 at 2025-01-17T03:53Z; last push 2025-05-19; MIT; not archived. README: "The `ForceSimulation` module is stable in terms of public API now"; the roadmap's Metal column is empty; "the performance in Debug build is ~100x slower than Release build." | `Package.swift` is `swift-tools-version: 5.9` with macOS 14+, so it builds in Swift 5 language mode inside a Swift 6 app (fine). 411 stars, 7 open issues. (H) |

### Missed items (important for Halo)

- **M1. The toolchain blocks the report's primary agent backend.** mlx-swift-lm 3.33.0 depends on mlx-swift 0.33.x, and mlx-swift has declared `swift-tools-version: 6.3;(experimentalCGen)` since 0.31.x (0.32.3 and 0.33.0 both checked). This machine runs Swift 6.2 (Xcode 26.0.1), checked with `xcrun swift --version`. I tested it locally with a scratch package pinned `exact: "3.33.0"`, and `swift package resolve` failed: "'mlx-swift-lm' 3.33.0 depends on 'mlx-swift' 0.33.0..<0.34.0 and 'mlx-swift' >= 0.31.5 contains incompatible tools version (6.3.0)". Reports 04 and 08 already flag this. Report 06 should say plainly that every MLX item in Section A6 and B4 (ToolCallProcessor, MLXGuidedGeneration, MLXEmbedders, MLXRerankers) depends on upgrading first to macOS 26.6+ and Xcode 27.x (Swift 6.4). (H)
- **M2. macOS 27 and Xcode 27 shipped on 2026-09-14.** Apple's Xcode support page lists Xcode 27 to 27.2 with the macOS 27 SDK and a requirement of **macOS Tahoe 26.6 or later** ([Apple](https://developer.apple.com/support/xcode/)). `MLXFoundationModels` builds whenever the trait is on and the 27 SDK is present, and it is used behind `if #available(macOS 27.0, *)`. Halo therefore does **not** need a minimum OS of 27 to use it. Building with Xcode 27 and shipping with a minimum of macOS 26 is enough, with the bridge lit up at runtime on 27. That reframes open question Q4 and the "later migration path" row in A6. (H for the dates and requirements, M for the design implication)
- **M3. MCP Swift SDK 1.0 is close.** All 36 parts are merged into `rel/1.0.0` and the umbrella PR is ready for review. Building the `MCPConnection` layer against 0.12.1 and then migrating within days or weeks is wasted work. Consider developing against `rel/1.0.0`, pinned by revision, with a switch to the 1.0.0 tag when it lands. Also note 1.0's macOS 15 minimum. Risk: 0.12.1 only speaks `initialize`-era protocols, so it cannot talk to a server that implements only 2026-07-28. (M)
- **M4. GRDB custom SQLite builds are incompatible with SwiftPM** (per GRDB's own doc) and pin SQLite 3.47.2. The sqlite-vec fallback ("custom SQLite build") therefore costs more than "M on effort" suggests. The brute-force Accelerate plan is even more clearly the right default. (H)
- **M5. Tool-input validation versus the 2026-07-28 spec.** The spec loosened `inputSchema` to any JSON Schema 2020-12 keyword and added `$ref` resolution requirements (SEP-2106), and clients SHOULD follow them when validating. mlx-swift-lm's strict validator treats `$ref` and `pattern` as uncertain. Halo needs either a full 2020-12 validator for MCP tool arguments, applied before dispatch, or `$ref` inlining before handing schemas to the model, XGrammar and the validator. (M)
- **M6. EmbeddingGemma 2 needs task prompts.** Retrieval quality depends on asymmetric prefixes. Queries use `task: search result | query: {query}` and documents use `title: {title or none} | text: {content}`. Queries and documents must also share one MRL dimension. Bake these prompts into the embedder wrapper and include the prompt version in `embedding.model_id`. (H, [card](https://huggingface.co/google/embeddinggemma-2))
- **M7. Embedding values change across library versions.** The mlx-swift-lm 3.33.0 notes say EmbeddingGemma now uses bidirectional attention and "Embedding values change to match the reference (#654)". Key `model_id` on model id plus library or implementation version, so a dependency bump triggers the background re-embed instead of silently mixing vector spaces. (H for the change, M for the remedy)
- **M8. The "Let Me Speak Freely" evidence is disputed** (see claim 6). The newer 2026 "Thinking Before Constraining" paper is better support for the structural-tag design. (M)
- **M9. KV-cache reuse, spike item 8, is partly answered in 3.33.0.** `ChatSession` reuses the KV cache across turns for text-only prompts on several VLMs (#700). It also adds `fork(history:)`, `interrupt(response:)`, mid-turn steering and `PrefillParameters.prefix` reporting of the reused prefix. These cover parts of the agent loop (Stop button, branch-on-approval). (H for the API list, L for fit until spiked)

### Could not verify

- Whether `sqlite3_vec_init` works per connection on Apple's system SQLite. A local compile-and-run test was denied by the permission system, as it was for the original author. It remains the S3 spike item.

Overall reliability of the body: **high**. Every decision-critical fact checked out against primary sources. The corrections are one status detail (PR #372 is not a draft), small API naming, and context the body leaves out (the toolchain blocker, the macOS 27 and Xcode 27 timing, the contested JSON-mode evidence).
