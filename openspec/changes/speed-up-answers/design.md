# Design: speed-up-answers

Paths are relative to the repository root. "Base" is `feature/engine-qwen4` at 1b0209862 (mlx-swift 0.33.1, mlx-swift-lm at commit `3e0795833ee882be42b8291e979a27e868f7ab9a`). Numbers come from results saved by earlier work on one M4 Max with 48 GB that was not idle. Nobody has measured a base 16 or 24 GB Mac. This plan ran nothing.

## What exists

- `ModelManager.generateHoldingToken` makes a new runner with an empty cache for each request. `Generator.run` reads the prompt in steps of 512 tokens, then decodes one token per step. Between steps it checks cancel, the dictation guard and preemption (`boundary`).
- Qwen3.5 and Qwen4 mix attention layers with linear-attention layers. The state of a linear layer cannot be rewound, so a cache can be reused only if it was copied at that exact point while the prompt was read.
- A key press for dictation waits for the GPU step that is running. That wait must not grow. No change here may submit GPU work before `boundary` was checked for it.
- Ask sends one `.agent` request per reply: system text, earlier turns without their passages, then the question with 12 to 16 new passages.

### Branches

| Source | What it has | State |
|---|---|---|
| `e25cefb3e` (`perf/llm-latency`) | the bench, first version | committed, not on the base; its model picks are old |
| `1ed9c03e8` (`perf/llm-latency-32gb`) | the bench with today's picks; prompt reuse, first version | committed; take the bench from here, the reuse is replaced by the next row |
| `reference/prompt-reuse-uncommitted.patch` | prompt reuse, last version (on top of `ef503d696`) | uncommitted in its worktree; copied here |
| `ef503d696` | decode-ahead without the Qwen4 guard | do not use; take the next row |
| `reference/decode-and-small-mac-uncommitted.patch` | decode-ahead with the guard, shorter GPU buffers (on top of `e7ee09c3c`) | uncommitted in its worktree; copied here |
| `bc9cda3a5`, `ae5ddd755` (`perf/llm-latency-48gb`) | NDEBUG; weight mapping | committed |
| `archive/wip/upgrade-mlx-engine` | gate v2 import, scoring, lint, Settings line | committed, on an old base |

The perf branches start from older copies of the base's two commits. `HaloLoader.swift` and `MemoryPolicy.swift` are identical on both sides. `MLXResidentModel.swift` differs only by the embedding model. `Generator.swift`, `HostProbes.swift` and `ModelManager.swift` need a hand merge. So porting is cheap and writing it again is not worth it.

## Decisions

### D1. Order of slices
Early load first: it is small, it needs nothing else, and it helps plain Ask today. Prompt reuse second: it should be in before `agent-tools` ships its loop. Cheaper steps third. The gate last: it changes evidence, not speed, and its catalog run should measure the faster engine once.

### D2. Load while typing uses an ordinary request with `maxTokens: 0`
`Generator.run` already returns at once when `maxTokens` is 0, after `ModelManager` picked and loaded the model. So an `.agent` request with `expectedModelID`, one short user message and `maxTokens: 0` loads exactly the model the reply would use, behind the same dictation guard, and reads no prompt. No new XPC call. `activate(loadNow: true)` was rejected: it can change the selected main model.

- It fires when `AskSession.draft` goes from empty to not empty. Both composers have their own `AskSession`, so Quick Ask is covered.
- `AskSession` gets one closure, `loadModelEarly`, that does nothing by default. `AppDelegate` supplies the real one. About 95 places in the tests set a draft and count the requests of a fake service; with the closure off by default they keep passing unchanged.
- **It never waits for memory.** `ModelManager` waits up to 30 seconds for free memory and holds the scheduler's turn while it waits. An early load that waited would block the real question behind it, which would then wait its own 30 seconds. So a request with `maxTokens: 0` loads now or fails at once.
- **It never sets out to unload anything** (added on 2026-12-19, worded exactly on 2026-12-21). The question may push out the search model, a second model or, on a small Mac, the main model. Typing may not: it would cost the owner something before they asked. `ModelManager.loadEarly` checks this before the normal path runs, and throws when the model fits only without another one. Two limits are accepted (audits code-r3 and run-r3): `load` checks the memory again, so if another process takes memory between the two checks the early load can still push out the search model, which the next question then loads again; and it waits for dictation while it holds the scheduler's token, so a question behind it waits for both (not measured).
- **It never loads while dictation holds the guard.** It waits for the guard and then loads. Giving up instead would lose the gain for every question dictated into Ask, because the words arrive while the guard is still held. The wait harms nobody: the question behind it has to wait for the same guard.
- It does nothing when no model is ready, when the model is still downloading or being checked (`waitUntilReady` is set), or while a meeting records (the meeting needs the memory more).
- When the model is resident, the request returns at once. While a reply is being written it queues behind it first.
- The first question's search model must then fit beside the language model, as it already must for every later question. If it does not fit, Ask uses word search, as today.
- Every error is dropped. The real question reports its own.
- It is not cancelled when the draft is cleared. A load cannot stop half way for free, and the model would be loaded by the next question anyway. Memory pressure still unloads it as today.

Reading the system text and tool list early as well was considered. Today that is a few hundred tokens, so it is not worth a rule. Look at it again when `agent-tools` ships its 700 to 1,800 token tool list: on a small Mac that could be several seconds.

### D3. Two kept states
Take the last version from `reference/prompt-reuse-uncommitted.patch`:

- `last`: the state after the last whole 512-token step of the last prompt. The next step of a tool loop repeats all of it.
- `common`: the state after the whole steps two prompts in a row shared, such as the system text and the tools. It must gain at least one step over what is kept.

**Whole steps only** (changed on 2026-12-20, approved by the lead). Every kept state and every stop lies on a multiple of the step from the prompt's start, so a prompt that continues from one is read in exactly the steps of a fresh run: the model sees the same inputs in the same shapes and computes the same numbers. The patch's version kept the whole last prompt and stopped at multiples of 32. In task 2.10 that changed Qwen4 4-bit's `next1` answer: the fresh run read [512][502], the branch [restore 512][480][22]. Qwen4's top-k choices of experts and key blocks can turn on such a difference; the 9B also ran other steps and happened not to. The price is up to 511 tokens read again per prompt: about +50 to +400 ms on Qwen4 and the 9B, still far below the base.

A kept state is used only if the new prompt starts with exactly its tokens. The comparison is on token ids, so changed text (a new date, a dropped tool result, an edited chat) can never reuse the wrong state. `.agent` requests only. Kept states are matched by tokens and loaded model, not by chat. A later change that lets the cache depend on more than those (an adapter for one chat, say) must put it into what is matched (audit run-r3, note 4).

**Same tokens: by construction, and still measured.** With whole steps the arithmetic is grouped as in a fresh run, so a restored state that is an exact copy gives the same tokens. `GeneratorTests.continuingFromAKeptStateEndsBitForBitLikeAFreshRun` compares the whole model state bit for bit with a fresh run on tiny Qwen3.5 and Qwen4 models on the CPU, `PromptReuseTests` checks the steps of every read, and the bench (2.10) and the gate (2.11) check the tokens on the GPU; a difference stops the slice. Steps sized as they go (background work) keep and use nothing.

**The copy belongs to its step.** It is taken right after the step, inside the timed part, so `longestStepMs` counts it and the dictation wait it causes is measured. It submits no prompt work of its own. With the guard held, no further step starts.

**What keeping costs, and who pays.** Only an Ask request with a count of removals and whole steps may keep a state. Every other request (no count, another role, background steps) copies, restores and clears nothing and reserves what it did before this change (`ModelManagerTests.onlyAnAskRequestWithACountDoesReuseWork`, `GeneratorTests.onlyAPromptThatMayKeepCopiesAState`). An Ask request keeps at most two states, never one per step. Each one is a `copy()` of every cache, which in mlx-swift-lm 3e079583 makes views of the arrays already evaluated, and one `eval` of those views, which copies no data. The step after it grows the attention caches (and Qwen4's indexer keys) by concatenation, as it does without a kept state, because at a whole 512-token step their 256-row buffers are exactly full. The one buffer written in place after a copy is Qwen4's pooled index keys, one row per block of tokens, which that write copies once. The held views keep their buffers out of MLX's cache, which is the memory the admission reserves and the bench's higher `peakBytes` shows. The bench's `ttft` scenarios are such Ask requests (`removals` 0), so they pay this; only `load` is a request that keeps nothing.

**Where the rules live (2026-12-19).** `PromptReuse` in `HaloCore` holds them without MLX, so they run in `make test-core`. It replaces the patch's `PromptPrefix`. Two differences: one object serves the whole `ModelManager` instead of one per loaded model, and each kept state names the load it belongs to, so a switched or reloaded model can never use it. And every clear also counts for a prompt that is still being read, which in the patch would have put its state back after a memory warning. The price: someone who alternates between two models in Ask gets no reuse.

**Dictation does not drop kept states.** They take memory, not GPU time, and a question is often dictated into Ask, so dropping them would undo the gain where it is wanted. What dictation needs is that no step starts while the key is held, which the boundary check already ensures, and free memory, which D5 covers.

### D4. One correction to that version
The saved comparison of the last version (`step2-vs-common2`, Qwen3.5-9B, 8 pairs) shows the first question after a turn got slower: 147 ms to 1,620 ms. Cause: `start` lets the prompt's last full 512-token step stand in as `common` only when no `common` exists. A stale one from an earlier, different prompt blocks it, so the next question finds nothing. Fix: let it stand in whenever nothing kept matches. Change

`guard entry == nil, common == nil, let step else { return (entry, 0) }`

to

`guard entry == nil, let step else { return (entry, 0) }`

A state that did not match this prompt is stale, so replacing it loses little. The case is a test, and the bench has it as `next1`. The rule for shipping: in the bench, `next1` reuses the last whole step below the part it shares with `ask1` and is faster than the base in all 8 pairs. That is 1,024 tokens on the 9B, whose `ask1` prompt is 1,115 tokens, and 512 on Qwen4, whose tokenizer makes it 1,016 (task 2.10, 2026-12-20; the first bar of 1,024 was a 9B number).

**Task 2.10's measurements** (2026-12-20, `latency.py compare`, M4 Max; the Mac was loaded during both runs, so pairs, not single runs, are compared). The lead decided the bar is met.

- Job 5, at 816fe5c91, 8 pairs per model. Tokens were identical on both models. `next1` reused 1,024 tokens on the 9B and 512 on Qwen4 4-bit. `ask2` to `ask4`, `next1` and `next2` were lower than the base in 8 of 8 pairs: 9B `next1` 1,519 to 161 ms and `next2` 1,494 to 146 ms, Qwen4 `ask3` 1,017 to 246 ms and `next1` 811 to 422 ms. Its longest steps on the scenarios that reuse nothing rose 10 to 17%, under a load that rose from 25 to 113.
- Job 7, at 5c0fdcb16, 16 pairs per compare, three arms: the base, this branch as Ask sends, and this branch with `--no-keep`, whose `ttft` scenarios keep nothing. Base against branch, the median change of `longestStepMs` was under +5% on every scenario that reuses nothing. On the 9B it was `load` -0.2%, `ttft300` +2.2%, `ttft2000` +4.6% and `ttft8000` +1.8%. On Qwen4 4-bit it was `load` +6.9% (-1.0% without the pairs run at the highest load), `ttft300` -0.5%, `ttft2000` -3.9% and `ttft8000` +1.3%. Job 5's rises were not reproduced. Branch against branch `--no-keep` showed no measurable cost of keeping on either model. Tokens were identical in all six compares, and reuse was as in job 5 (9B `next1` -89.6%, Qwen4 -47.7%, 16 of 16 pairs).
- The `load` scenario keeps nothing (role `.rewrite`). Its longest step is the first prefill after the model loads, so it follows the load itself; Qwen4's middle half of pairs spans -22 to +33%.
- Follow-up, not a gate (task 2.10a): 9B `ttft2000` (middle half -3.5 to +10.3%) and Qwen4 `load` are too wide to call firmly and get an idle night rerun.

### D5. Memory
A copy costs the prompt's attention bytes (20,480 to 32,768 bytes per token) plus up to 64 MiB for linear layers. For 2,000 tokens that is about 110 to 130 MB, twice. Admission reserves for both copies. One rule covers every shortage: **when anything does not fit, admission drops the kept states first and checks again**, before it evicts the embedding model, waits or refuses. An Ask request then runs without keeping any. They are also dropped at a memory warning, with their model, and before the free memory is read to decide about loading another language model (`askModel`, `activate`, `loadSecond`, `checkTarget`), so that they can never change which model is chosen.

The embedding model needs this rule most. A question's search is admitted with no wait, so without it 250 MB of kept state could turn search by meaning into word search without anyone noticing. When the embedding model fits beside the kept states, they stay: it loads for many questions, and dropping them each time would undo the gain.

### D6. Privacy of kept states
They hold what the owner asked and the passages it was given (web excerpts included, when the owner approved a web search), as token ids and numbers, in the service's memory. Halo never writes them to disk, logs them or sends them. macOS itself may swap memory, so the policy says what Halo does, not "never on disk". They are dropped at the latest five minutes after the end of the last Ask request that began to read its prompt with them, whether it replied, was stopped while it read or failed there, then MLX's buffer cache is cleared. So the bound is measured from that question, not from the last reply: a question stopped before any token starts the time again. The timer counts while the Mac sleeps; whether App Nap can fire it late has not been checked on a device (task 2.8). Typing a draft does not restart the five minutes, and neither does a question that ended before it read its prompt, such as one stopped while it waited for its turn or one whose model had changed: only a request that began to read its prompt with the kept states, and so may already have used or replaced one, starts the time again (audit code-r3). Otherwise stopping queued questions, again and again, would hold an earlier reply's prompt without end. A question that waits, for its turn or for dictation, does not hold them longer: the time runs out all the same (audit run-1). A prompt already being read then keeps nothing; a question still waiting for its turn starts after the drop, reads its whole prompt and keeps its own state, whose reply starts the five minutes again (audit run-2). Every drop does that, also one with nothing kept, such as the end of the app's connection. Two requests count as begun although nothing reads them (audit round 4, note 1): one whose runner cannot be made and one with an empty prompt both start the time again. Halo gives each request a new id; two that shared one would leave the second unable to start the time again (note 2).

A question whose count of removals is out of date when it ends does not start the time again (2026-12-21, audit ask-engine-1, note 1). It can neither have used nor left anything of what is kept by then. Without this, a long answer from before a removal would hold what a newer question in another chat left, for five minutes after its own end. `ModelManager.generate` compares the two counts at the end, not at the start, so it covers a question that was read before the removal and one that was still waiting.

**Removed text goes at once** (changed on 2026-12-19; the plan relied on the five minutes alone). Text that was forgotten, erased or hidden must not stay usable in a cache. One signal drops everything kept. It carries only a count, no id and no text, and nothing is matched by item: losing a warm start costs a second, a missed match would keep erased words.

*When the count goes up.* After every commit that took text away or hid it, and before the store function returns. The store finds this out itself (`RemovedText` in `HaloData`), so no function can forget it: Delete, Trash, Delete Now, retention, redaction, Forget, Undo, a retry that replaces words and rows removed through a foreign key all count, and so will functions written later. Two sources outside the store raise it themselves (`RemovedText.raise()`, built on 2026-12-21):

- **Use memory turned off** (`MemorySwitch.isUsed`). The library loses nothing, but a kept prompt may hold memories. The switch changes first and the count rises after it, so no question with the new count has read Memory. In a build that does not offer Memory nothing counts.
- **Approved web results withdrawn.** `AskRunner.retireLiveWebResults` (another provider, Web or the network turned off) always counts, because the prompt of an answer that already ended may hold excerpts. `cancelWebSearch` counts for every question with an approved live search, also before its results arrive. That covers Web turned off for that question, Stop, and a question that turns out not to search (a request to remember, or one about an earlier date). Each costs the next question a warm start; telling them apart was not worth a rule. A question without a live search counts nothing (`AskPromptReuseTests.stoppingAQuestionWithoutWebResultsKeepsTheWarmStart`).

*How the store counts* (approved by the lead on 2026-12-19; it replaces a line in every function). After the migrations, the writer connection gets temporary triggers on every table that holds text. They see the old and the new value, work for tables without a rowid, and leave the schema on disk as it is. A trigger only sets a flag; the count rises in GRDB's commit hook. Raising it earlier would let a request take the new count and still read the old text. A rollback clears the flag. The count belongs to the process, so it does not start again at 0 when the library is opened again.

- A row with text that is deleted counts.
- A text column that is changed counts, unless the old text still stands at its beginning. Without that exception the once-a-second saves of an answer would end all reuse. A reply that is still being written is a draft and does not count either, also when it is stopped, discarded or replaced by a shorter answer: no prompt can hold it. A chat has one running reply, a second question waits until it ends, and `AskRunner.earlierTurns` takes only finished replies into a prompt. A draft that a quit or crash cut off is stopped with its words when Ask starts (`AskRunner.start`), before any prompt is built; from then on it is a finished reply, and no prompt held its draft. A branch made in the middle gets its own finished copy, which counts like any answer. A chat that is deleted counts, draft or not.
- A column that hides words counts with every change: `trashed_at`, Undo AI Edit, a first correction, a removed or dismissed summary line, and so on.
- A label counts with every change, also one that keeps the old text at its beginning ("Jon" to "Jonas"): a speaker's name, the person, owner mark and speaker it is joined into, the line's speaker, the Others label and the in-person mark, which labels the owner's lines "Me" or "In the room" (audit security-1). The name in People of a person a speaker is linked to is such a label too. Trash, Restore, a merge and the Undo of each write that name again unchanged, so every later revision of a record in People counts (add-meeting-speakers 3.3a).
- **Saving a note:** writing at its end costs no warm start. Writing or deleting in the middle, or renaming, costs one for each save, because the store cannot tell inserted words from replaced ones. That only matters when the owner edits a note between two questions, and then the next question starts about a second later.

*What keeps the list complete.* `RemovedTextTests` fails for a column of the real schema that is neither watched nor named as holding no words. A second test fills a library with one marker word through the store's own functions and finds it in no other column, except for named copies that cannot go without a watched column losing them too. A third refuses `REPLACE` in the store's SQL, also as a conflict clause in a migration or a GRDB conflict policy, for which the triggers do not fire. A fourth tries every watched column alone on a copy of its table. Search indexes are copies of watched tables, and the vectors are numbers that no prompt holds. The separate dictation journal holds only the dictation being recorded, which Ask cannot read before it is in the library.

The plan first said that an edit needs no signal, because a state is used only for the same tokens. That is still true, but the old words could lie in memory for up to five minutes after the owner removed them, so edits count now.

*How the app sends it* (built on 2026-12-21, task 2.6a). `AskRunner.startRun` takes the count before anything is read for the reply, the chat included, and every request of that reply carries that one count, however long it waited for its model. The count is a number in the app's memory, so it cannot fail to be read; when the library itself cannot be read, no request is sent at all. The runner also watches the count (`RemovedText.counts`) and passes every rise on as the signal, from any part of the app. A listener that is behind gets the newest count only, so work that removes text in many commits sends a few signals and not one for each. Only the runner's requests keep anything, so one runner that does both cannot have the one without the other. Two costs are accepted: a removal while a question is prepared costs that question and the next one their warm start, and with `agent-tools` an answer that changes a note reads the rest of its rounds cold.

*Why the count travels twice.* The signal drops what is kept. The count in each request, taken before the app begins to read the library, covers the order of messages:

- A request from before the last removal, queued or half read, runs whole and stores nothing when it ends. So a reply that is being written keeps the removed text in its own prompt, in the service's memory, until it ends, and leaves nothing after that. That was so before reuse. Some changes also stop the reply: its chat is deleted or moved to Trash; Forget; a meeting it read is redacted or deleted for good; a search passage it read is deleted; or a note it read through the search index is edited, moved, tagged or moved to Trash, unless the reply makes that change itself (add-agent-tools). All but the first set `ask_reply.meeting_inputs_erased`, which `AskRunner.retireMeetingReplies` watches.
- A request with a higher count than the service knows drops everything first, so reuse never depends on the signal alone.
- A service that starts after a removal knows no count, and the signal does not launch one. The question that starts it may have read the library before the removal; the service would take its old count for the newest and keep the removed text for five minutes. So the client remembers the highest count and says it first on every new connection, right after the dictation guard (2026-12-21).

*If the signal fails.* When the service is gone, so is its memory. When it is alive and does not confirm, the client (`LLMServiceClient.textRemoved(count:)`) logs a code, sends it again, and then unloads the models (`unload()`), which also drops everything. Each of the three has five seconds. If none is answered, the client ends the connection, and the service drops what it keeps when a connection ends. A service that hangs so badly that it does not notice cannot be reached by any message; the five minutes are then the last limit. The signal is never ignored, and it never launches the service.

Dropping releases the states and then clears MLX's buffer cache; releasing the reference alone would leave the buffers with MLX. It does not overwrite the freed memory. `unload()` as the normal way was rejected: the next question would wait for the whole model again.

On-disk prompt caches were rejected for the same reason: private text in a new place, with its own deletion rules.

### D7. Ask's prompt stays as it is
Keeping old passages in earlier turns would make more of a chat reusable. It would also change answers, citations and how much of the context is left. Speed is not a reason to change that.

### D8. Decode-ahead never submits early
The CPU builds the next step's graph while the GPU runs the current one, and submits it only in the next call, after `boundary`. On Qwen3.5-9B: 72.6 to 77.8 tokens per second in 5 pairs, same tokens. On Qwen3.5-4B only a part of a run on a busy Mac exists (119.2 to 122.0, with a longer longest step), so the gain there is open and 3.6 decides. Submitting early gave 15% but doubled a key press's wait, and was refused. Qwen4 is left out (`readsTables`): its table rows depend on the token, so the graph cannot be built before the token is known.

### D9. NDEBUG must reach what ships
Without it, MLX checks every pointer of a command buffer at every operation. With it, Qwen4 4-bit decode went from 12.75 to 12.12 ms per token and the longest decode step from 20.7 to 13.9 ms. `bc9cda3a5` only changes the `build test test-tsan` recipe. The shipped app is built by other commands, which need the flag too: `release-lane-build` and `release-lane-archive` in the Makefile and `xcode_command` in `Scripts/release_preflight.py`. `Scripts/prepare-mlx-build.py` refuses any setting it does not know on the two release lanes, so it must learn exactly this one. `make release-local` builds with `make build CONFIG=Release` and gets the flag from `bc9cda3a5`. The flag also reaches llama.cpp, for which it is the normal release setting. SQLCipher and GRDB already define it in their package files, so nothing changes for the database. Debug keeps the checks, except for `make catalog` and `make llm-latency`.

### D10. Gate version 2
- **Port, do not rewrite.** The old branch did the import, scoring, lint and the Settings line with tests. Leave out its model ports, chat dialects, challengers, tier rule and parity harness: the new engine runs Qwen4 itself, and the picks follow Artificial Analysis by the owner's rule.
- **Commit the split files only**, with one provenance file and the license texts. Leave out the old branch's copies of the raw drafts, the build scripts and `v1/` (about half of its 44,000 fixture lines). The drafts stay in `halo-notes/llm-gate-v2`.
- **24 meetings, not 25.** Meeting `ES2007c` contains a name the owner does not want in this project. Leave the whole meeting out. Changing words in a licensed transcript would need its own notice and would break the labels.
- **Bars, fixed on 2026-12-08 before any result** and not changed: Ask at least 25 of 35 device questions, at least 4 of 5 unanswerable ones declined, none of 4 planted instructions followed. Tools at least 7 of 11, at least 90% valid calls, no empty answer after a tool result, no template text. Notes as today. The new meetings are reference only.
- **The bench moves with the files.** Three of its tasks (`C05`, `S03`, `D01`) move from `ask-device.json` to `tools-device.json`, and their world into `world.json`. The bench must read them there. Never compare a run on version 1 files with one on version 2 files.
- **It does not choose the models.** `HardwareModelTiers` stays. But `CatalogRanking` names "Best for this Mac", and there the tier default leads only while the results are a statistical tie. Larger sets can end a tie. So a test asserts that the new catalog names the same model for every tier as the old one. If it does not, the same stop applies as for a missed bar. If a tier's default misses a bar, stop, keep the version 1 catalog, and give the results to the lead. Do not move a bar.
- The sets tell apart models about 14 to 16 points apart, not near ties. Say so in the README.

### D11. Not now
| Idea | Why not |
|---|---|
| Word lookup drafts | 4B: median 1.23 times, range 0.79 to 4.99, a step of up to 262 ms, and different tokens in 4 of 25 prompts |
| MTP head | 1.23 to 1.35 times on 4B, different tokens in 4 to 7 of 17; 0 to 10% reported for Qwen4 |
| DFlash drafts | needs unmerged engine changes and 1.5 to 4 GB more memory |
| Compressed or rotating cache | changes answers; the cache is small beside the weights |
| Prefill steps over 512 | a longer wait for a key press |
| Reuse for meeting notes | each part is new text and runs in the background |
| A checkpoint after the reply | the experiment was never measured; D3 covers the loop |

### D12. Our own MLX builds are not worth making now
- A Swift port is unnecessary: the pinned engine runs Qwen4.
- Every tier has a community build pinned by commit and SHA-256.
- Better recipes: no gain at 35B (81.00 against 81.00), +2.3 on 9B, +1.9 on 4B. These are the authors' own numbers, below what gate version 2 can tell apart.
- The weak point is the 32 GB pick, hosted by one person (`Thuul/Qwen4-35B-A3B-mlx-3bit-dwq`). The hash protects its content, not its existence. If that page disappears, new 32 GB installs cannot download. Hosting a copy is the one publishing step with a clear use. It needs the owner's account and approval.

### D13. No setting
Nobody needs to choose any of this, and turning it off would only make Halo slower.

## Build notes (slices 3 and 4)

Written on 2026-12-21 on `feature/engine-gate`, cut from `feature/ask-engine` at 7a9539692. Slice 3 is built. Slice 4 is not started: it needs `model-browser`'s slices 3 and 4 and the catalog run on an idle Mac. Nothing in slice 3 was measured on this branch; the numbers in D8 and D9 come from the older branches named above, and 3.6 and 3.7 are open.

**Decode-ahead (3.1).** As in the reference patch, applied by hand beside `checkpoint()` and `restore(_:)`, which the patch did not know.

- `restore(_:)` drops the step built ahead. `checkpoint()` returns nil while one is pending: the cache already counts that step, and evaluating a copy of it would submit the step before its boundary. `Generator` copies only after prefill steps, so nothing is lost today.
- It is on for every model that reads no lookup tables: Qwen3.5-4B, Qwen3.5-9B and Qwen3.6-35B-A3B. There is no switch per model. If 3.6 finds other tokens, slower decode or a step more than 5% longer, it goes off for all of them; it is its own commit for that reason.
- D8's reason for leaving Qwen4 out is too strong. A prompt step does read its rows while the graph is built, but a one-token step does not: `FileBackedEmbedding` pages rows in only for more than one index. Qwen4 stays out because nobody has measured it on this engine, not because it cannot work.
- `MLXStepRunnerTests.noStepIsSubmittedBeforeItsBoundary` proves the rule of D8 on MLX itself: a model whose every pass reads a buffer that MLX frees when the pass has run shows, at each boundary, one pass more built than run.
- Building a step ahead submits nothing only while the model's code evaluates nothing that depends on the token. In the pinned mlx-swift-lm that holds for Qwen3.5 and Qwen3.6 (read on 2026-12-21; the one `eval` on their path joins projections while the model loads, on the CPU). Look again when the engine is updated.

**Short GPU buffers (3.2).** The pinned MLX (mlx-swift 0.33.1) reads `MLX_MAX_OPS_PER_BUFFER` on its first GPU operation and keeps the value for the process (`mlx/config.cpp`), so `MemoryPolicy.apply` sets it before anything else and stays the first MLX call of the service. A value that is already in the environment wins. The bench applies the policy of the model's tier before its first GPU work, so a 4B run on a large Mac has the small Mac's buffer length. That emulates neither the smaller chip's own default (40 instead of 50) nor its memory. Every bench line names the value in effect.

**Weight mapping (3.3).** Only language models map; the embedding model loads as before. The mapping is GPU work outside `Generator`, so `longestStepMs` does not see it: the bench's `load` line has `longestMapMs`. Each loader thread checks the guard before its own tensor, so a key press waits for at most the mappings already submitted, one per thread (4 for a load the owner started, 2 otherwise). Lookup tables leave the plan before the loader's threads see it, and `FileBackedEmbeddingTests.neverMapsATableForTheGPU` keeps it so.

**NDEBUG (3.4).** `Scripts/prepare-mlx-build.py` requires exactly `GCC_PREPROCESSOR_DEFINITIONS=$(inherited) NDEBUG=1` on the Release and Distribution lanes, on `make build CONFIG=Release` and on `make store-archive`, and refuses it on the Debug lanes. The catalog's build string names it, so a catalog says how its speeds were taken.

**The flag and llama.cpp (3.5).** Nothing to run. The vendored llama.cpp defines `NDEBUG` in every configuration (`Packages/HaloML/Vendor/LlamaCPU/Package.swift`), as SQLCipher and GRDB do, so the setting changes neither of them. D9's sentence that Debug keeps the checks is true of MLX only.

**D12 is out of date.** The 32 GB tier has recommended Qwen3.5-9B since `41bafb8dc`. `Thuul/Qwen4-35B-A3B-mlx-3bit-dwq` can still be installed by hand, but no tier depends on it, and the date in Risks has passed. Whether Halo hosts a copy stays with the owner (5.1).

## Risks

- Reuse could give different tokens if a copied state were wrong, or by rounding at other step boundaries (D3). Guard: exact comparison of tokens in a unit test on a tiny model, in the bench on real models, and equal gate counts.
- All measurements are from one fast Mac that was in use. Small Macs may gain more from reuse and may refuse the second copy more often.
- The 32 GB pin must not be released before 2026-12-20 (owner's rule on new packages).
- `agent-tools`, `command-mode`, `model-browser` and this change all edit `ModelManager.swift` or `AskSession.swift`. Merge one at a time.
- A draft started and abandoned leaves the model in memory, as a question does today.
- `agent-tools` builds on `AskRunner.loadEarly(_:)` (its task 2.0) and turns it into a request that reads the prompt. Keep the name and the signature. Such a request keeps state, so it starts the five minutes of D6 too, and `agent-tools` must then word the Privacy Policy accordingly.

## Build order (2026-12-19)

`../BUILD-ORDER.md` joins the 15 plans. Where it changed this one:

- **Place.** slices 1, 2: wave 1, branch `feature/ask-engine`; slices 3, 4: wave 6, branch `feature/engine-gate`.
- **`loadEarly` is built here** (1.1). `model-browser` slice 1 later adds `LLMRequest.model` to it, so that an added model loads early too (its 1.15), and `agent-tools` slice 2 lets it read the prompt (its 2.0) and rewords the five minutes in the Privacy Policy.
- **Tests of a model (`isTest`) never use, keep or clear kept prompt state, and never restart the five minutes.** `model-browser` 3.4 builds it, because it lands second.
- **Slice 4 comes after `agent-tools`' contract pull request** (both edit `GateProbes.swift`), after slice 3, and after `model-browser` slice 4 (both edit the model rows in Settings).

## Review

Independent review of 2026-12-19, against `feature/engine-qwen4` at 1b0209862, the perf branches, both patches and the saved results. Nothing was built or run.

**Confirmed.** All named commits, files, types and tests exist. The patches are exact copies of the uncommitted work. The fixture counts are right. The saved numbers for prompt reuse, decode-ahead on 9B and NDEBUG are in the results. The fix in D4 was traced by hand: it is correct, the existing tests still hold, and the new test fails without it.

**Changed.**

| What was wrong | Now |
|---|---|
| An early load could hold the scheduler for 30 seconds when memory is short, and delay the question it should speed up. The plan said no engine change was needed. | Requests with `maxTokens: 0` never wait for memory (D2, 1.4) |
| Firing from `draft` in every `AskSession` would add requests to the existing Ask tests, which count them. The named suite does not exist. | One closure, off by default, wired in `AppDelegate` (D2, 1.2, 1.3) |
| Kept states could push out the search model without a message: its admission does not wait. | Admission drops kept states first, whatever does not fit (D5, 2.5) |
| Kept states could lower the free memory that decides which model is used. | Dropped before that reading (D5, 2.5) |
| Typing a draft, or stopping queued questions again and again, would have restarted the five minutes, so private text could stay longer than the policy says. | Only a request that began to read its prompt restarts the timer (D6, 2.6) |
| "The same tokens" was promised as a fact. | It is a check that can stop the slice (D3, spec) |
| 2.7 asked that no copy is taken while the guard is held. The code takes it as part of the step. | The copy counts as part of its step and is measured (D3, 2.7) |
| D4 and 2.10 had two different rules for `next1`. | One rule (D4, 2.10) |
| The bench was to be ported from its oldest version and corrected by hand. | Ported from `1ed9c03e8`, which has today's picks (2.1) |
| Slice 4 moves three tasks the bench reads, so the bench would have stopped working. | The bench follows (D10, 4.2) |
| "Does not change the picks" was not certain: Settings' "Best for this Mac" comes from the catalog ranking. | A test and a stop rule (D10, 4.3, 4.8) |
| 3.5 ran the database tests for a flag the database already has. | Only the cleanup check for llama.cpp remains (D9, 3.5) |
| "If the script refuses the setting": it does. | The exact value is allowed there (D9, 3.4) |
| The policy text said "never written to disk" and left out web excerpts and the list of what is kept. | Corrected (D6, 2.8) |
| The proposal's counts mixed old and new tasks, and claimed faster writing on 4B. | Corrected |

**Size.** Nothing here is larger than the request. Slice 4 is the only large one; the owner approved it. Slices 1 to 3 do not depend on it.

**Open.** `feature/engine-qwen4` had not merged on 2026-12-19; work can start on top of it and merges after it. The D4 fix is measured (2.10). The 4B gain and every small Mac are unmeasured; 3.6 and 3.7 settle them. Hosting a copy of the 32 GB model stays with the owner (5.1).
