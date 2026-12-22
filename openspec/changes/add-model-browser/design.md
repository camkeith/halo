# Design: add-model-browser

## Context

Read against `feature/engine-qwen4` (1b0209862), which sits on `next-base` (3b5e97e42). Line numbers drift; names do not.

What already exists and is reused unchanged:

- `ResourceCoordinator.register(_:)` takes any `ModelSpec` at run time. Its queue pauses, resumes, checks disk and Offline, and comes back paused after a relaunch.
- `ModelStore` checks every file's SHA-256 and installs with one rename. `VerifiedStamp` covers later loads.
- `LanguageModelCoordinator` runs the quick check and the speed check after any registered model becomes ready, and keeps results per id, revision and engine.
- `ModelManager.speedCheck` and `activate` take any well-formed `ModelSpec`. `quickCheck` does too, but it was written for Qwen and needs the changes in D8 and D13.
- `ModelEgressPolicy` gives permits, cancels on Offline and refuses stale work.
- `CatalogListView`, `LanguageModelsSection`, `LeavesMacCartouche`, `HaloDestructiveConfirmation`.

What blocks an added model today:

- `LanguageModelCoordinator.specs` is fixed at launch. `qualifiedAskModels`, `hasNoAskModelFiles`, `askModelOverride`, `chooseAskModel`, `askModel` and `summaryModel` read `ModelRegistry.languageModels` instead of `specs`.
- `ModelManager.askModel(id:)` resolves an id only through `ModelRegistry.languageModels`.
- Size, fit and speed words come only from a catalog entry's geometry.
- `LanguageModelsViewState.make` lists no row for a model in phase `missing`, so an added model would vanish after Cancel.
- The quick check fails every chat template without tools, waits forever for a model that can never fit, and is tried again without end after a crash. `LLMLastExit.crash` exists, but nothing ever writes it.
- Ask's reply mark and the summary's model name print the model id, which for an added model holds a 40-character commit.

## Decisions

### D1. Write it new, port four small files

The old branch is 86 commits and about 10,900 added lines on a base 837 commits old. A trial merge conflicts in 30 files. Its task list has 1 of 22 ticked and stops at eight questions for the owner. Much of it answers questions nobody asked: a separate pin and evidence store with device digests, a new qualification protocol over XPC, graph and cleanup probes, folder import and external engines. Its Offline work reached `next-base` in a newer form.

Port, then simplify:

| Old file | What to keep | What to change |
|---|---|---|
| `HaloModels/HubDiscovery.swift` | search, popular, cursor checks, 30 rows a page, 10 pages, 256 KB a reply | rename to `HubSearch`; also decode `downloads` |
| `HaloModels/HubDiscoveryHTTP.swift` | ephemeral session, no cookies, no credentials, no redirects, byte limit | rename to `HubMetadataHTTP`; send `Accept-Language: en`, as `HubModelFileSource` does. Without it macOS sends the person's languages and region, and the Privacy Policy names only web searches and note images as doing that |
| `HaloModels/ModelPreflight.swift`, `HubModelPreflight.swift` | pinned commit, LFS SHA-256 required, small files read and hashed at that commit | see D4: it would refuse almost every model people want |
| `HaloCore/Models/OwnerModelManifest.swift` | repository name rules, path rules, case and Unicode collisions, overflow | becomes `HubRepository` and `AddedModel`; no digest, no identity type |

Their tests (`HubDiscoveryTests`, `ModelPreflightTests`) port with them. Read them with `git show 'feature/add-model-browser:<path>'`. Drop everything else. The lead closes the old branch after slice 2.

**The old review had a fatal rule.** It refused any `config.json` with `quantization_config`. Every model mlx-lm converts has that key beside `quantization`; all four mlx-community models on the development Mac do. No test caught it, because the fixtures were hand-written.

### D2. Added models live in preferences, not in the library

`llm.addedModels` in `UserDefaults` holds an array of `AddedModel`, beside `llm.mainModel`, `llm.quickChecks` and `llm.speedMeasurements`.

Why not a table: the models must be registered before the download queue publishes its state, and must work while the library is locked or fails to open. The existing records about models are already in preferences. A model name is not the person's content. So there is no migration and nothing for `LocalStore`.

```swift
// Packages/HaloCore/Sources/HaloCore/Models/AddedModel.swift
public struct AddedModel: Codable, Hashable, Sendable, Identifiable {
    public let spec: ModelSpec
    public let modelType: String            // config.json model_type
    public let geometry: ModelGeometry      // estimated before the download (D5)
    public let isMixtureOfExperts: Bool
    public let memoryIsUpperBound: Bool     // has lookup tables the engine leaves on disk (D5)
    public let addedAt: Date
    public var id: ModelSpec.ID { spec.id }
}
```

Reset Settings leaves the list alone, as it leaves the downloaded files. A record that no longer decodes or is not well formed is skipped and the rest still load.

### D3. The id of an added model is `publisher/model@<40-hex commit>`

Halo's own language models use `publisher/model` as id. An added model includes the commit, so checks, speeds, the Ask choice and the service's loaded model can never be confused with an older revision of the same repository. `ModelSpec.displayName` falls back to the repository name, so Settings shows no commit except on the Revision line. Two places print the id itself: Ask's reply mark (`AskViewInputs`, `.generated(model:)`) and `MeetingSummaryMapping.modelName`. Both go through `HubRepository.name(ofModelID:)`, which drops the publisher and the commit. It also names a model that was removed since. Ask's mark then reads "on this Mac · Qwen3.5-9B-4bit", as its fixtures already show it.

One revision per repository: adding a repository that is already in the list, or that Halo ships (compared without case), shows that row instead of adding a second one. Updating is Remove, then add again. No update check runs.

### D4. Review before download

`ModelReview.inspect(repository:)` makes these requests, under one `ModelEgressPolicy` permit:

1. `GET /api/models/<repo>?blobs=true`: the current commit and, in the same reply, its files, sizes, LFS SHA-256, license, gated and private flags. The old branch used two requests for this. Limit 1 MB, because the reply also carries the model's configuration and lists of other pages.
2. `GET /<repo>/resolve/<commit>/<file>` for each kept file without an LFS digest, and always for `config.json`, `tokenizer_config.json`, the chat template and the weight index, to read and hash. These stay in memory. `tokenizer.json` is fetched only when it has no LFS digest.

The old transport refuses every redirect. Hugging Face may answer a `resolve` address with a redirect to a cache address on its own host, which would make every review fail, so the builder checks three real repositories first (task 1.3, not checked here: planning used no network). Allow one redirect, only for request 2, only to `https://huggingface.co`, after asking the permit again. Request 1 and the search still refuse redirects: there one means the model was renamed. A settings file kept in LFS on another host is refused.

Files kept in the spec, if present: `config.json`, `generation_config.json`, `tokenizer.json`, `tokenizer_config.json`, `chat_template.jinja`, `chat_template.json` (the tokenizer library reads both), `model.safetensors.index.json` and the weights. With an index the weights are the files it names; without one the only weight file is `model.safetensors`. Other safetensors files are left out: `HaloLoader` merges every one in the spec, so a second copy of the weights, which some publishers add, would double the download and break the load. Nothing else is downloaded, so no code from a repository ever reaches the Mac.

Refusals, each with its own sentence:

| Case | Words |
|---|---|
| Not a `publisher/model` name | Enter a name like publisher/model. |
| 401, 404 or a redirect | Halo couldn't find a public model with that name. Check the spelling. It may also be private, renamed or removed. |
| 403, or marked private or gated | This model needs a Hugging Face account. Halo doesn't sign in. |
| No weights as above, or no `tokenizer.json` | Halo needs an MLX model with safetensors files. Look for an MLX version. |
| `quantization_config` present without `quantization` | same sentence |
| The weight index names a file the repository does not have (L12) | This model names weight files that aren't there. Look for another version of it. |
| `model_type` not in `SupportedModelTypes` | Halo can't run <type> models yet. |
| A weight file without SHA-256, or a malformed list | Halo can't check this model's files, so it won't download it. |
| `auto_map` in `config.json` or `tokenizer_config.json` | This model needs its own code to run. Halo doesn't run code from a model. |
| No chat template, or one over 64 KB | This model isn't made for chat. |
| `max_position_embeddings` stated and under 16,000 (`FitEstimator.agentContext`) | This model reads too little text at once for Ask. |
| Layer or head counts missing | Halo can't tell how much memory this model needs. |
| Over the memory budget (D5) | Needs 24.1 GB of memory; Halo can use 20.8 GB. |
| 429 | Hugging Face is limiting requests. Try again later. |
| Offline | Halo is Offline. Turn off Offline in Settings > Privacy to add a model. |

Why 401 means "couldn't find": without an account, Hugging Face answers 401 for a name that does not exist as well as for a private model, so a typing error would otherwise ask for an account. Task 1.3 confirms it.

Why a missing `max_position_embeddings` passes: the engine has a default for it, for example for Gemma 3, whose published configurations may leave it out.

A disk shortage is not a refusal here: the existing download row already says it.

**License.** Shown as the publisher states it (the `license` tag, `license_name` when the tag is `other`, a list joined with commas), or "The publisher states no license." An unexpected form never fails the review. `ModelSpec.attribution` is "Published by <publisher> on Hugging Face.", so About credits an added model like the others. Halo does not judge it: the person downloads it for themselves, and the Terms already say they agree to that license. The old branch's allowlist is dropped.

`SupportedModelTypes.all` in `HaloCore` is copied from `LLMTypeRegistry` at the pinned engine commit, without `nemotron_labs_diffusion` (not a left-to-right text model) and `gpt_oss` (it writes channel marks around every answer, which Halo does not read, so it would fail the quick check after a 12 GB download). An engine test fails when an entry is no longer registered.

### D5. Fit before download is an estimate, and says so

`KVGeometry` moves from `MLXResidentModel.swift` to `HaloCore/LLM/KVGeometry.swift` (it only needs `JSONDecoder.allowsJSON5`). Then `AddedModel.geometry` uses:

- text weights: the sum of the safetensors sizes. This counts picture parts the loader skips, so it is 0.7 to 0.9 GB above the catalog for Halo's Qwen3.5 and Qwen3.6 models,
- KV bytes per token: `KVGeometry`,
- decode bytes per token: the same sum for a dense model. For a mixture of experts the active share is unknown before the download, so no speed is shown until the speed check has run ("Speed is measured after the download").

The rule is the one Halo's own models follow: `FitEstimator.resident` at `notesContext` against `LLMBudget`. Words: "Needs about 9.8 GB of memory. Fits this Mac."

**Lookup tables.** Qwen4 keeps about 11.5 GB of tables on disk, which the estimate counts as memory. People will look for Qwen4 builds, so refusing them would be wrong. For `qwen4_moe`, `qwen4_moe_text` and `qwen4_exp` the figure is an upper bound: "Needs at most 33 GB of memory", and Download stays available even when that is over the budget. The service subtracts the tables itself, and the quick check decides (D8). Once such a model has passed, the row and Compare count it as fitting and say "Runs on this Mac." instead of the figure.

**Below 16 GB** there is no budget. An added model may be no larger than Qwen3.5-4B's files; otherwise: "Too large for a Mac with this much memory."

### D6. The request carries the model

`LLMRequest` gets `public var model: ModelSpec?`. `ModelManager.askModel` uses it when it is well formed (`isWellFormed`) and its id equals `expectedModelID`, else throws `malformedSpec`; without it the registry lookup stays. Both lookups in `askModel` (the empty service and the second model) use it. Everything after that (beside, borrow, admission, stamps, SHA-256) is unchanged. Only a spec crosses XPC, never a path, as today.

`AskRunner.Model` gets `spec`, set by `LanguageModelCoordinator.askModel` and `AskSession.retry(_:using:)`.

Alternative: `activate` the model first. Rejected: the chosen model could change between the two calls, which `askModel` was written to avoid.

### D7. Halo's models come first when Halo chooses

Added models are appended to `specs` after Halo's. `MainModelSelection.resolve` and `askModel` already fall back in that order, so an added model becomes the main model by itself only when no Halo model can do the job. Otherwise a person chooses it with Use as Main Model… or in Settings › Ask. It never appears as Best for this Mac, because `CatalogRanking` reads only the bundled catalog.

An added model always has a row, whatever its phase. A download that was cancelled leaves **Download** and **Remove...** on it. Halo's own recommended download row still shows while only added models are listed.

Removing an added model deletes its files, its record and its check and test results, after the existing confirmation. The text adds "It leaves your list. You can add it again."; without files on the Mac, that is the whole text. There is no Undo: the confirmation says what goes, and adding it again restores it. Delete Downloaded Models in Advanced removes added models the same way.

### D8. A model that crashes the service is stopped after two tries

`drainChecks` treats `LLMServiceError.cancelled` as "look again in 30 seconds", for good. An added model that crashes `HaloLLM.xpc` while loading would crash it every 30 seconds and on every launch.

`lastExit` cannot tell a crash: the service only ever stores `.memoryPressure`, and nothing writes `.crash`. So `LLMServiceStatus` gets `processID: Int32` (`getpid()`). `runQuickCheck` and `runSpeedCheck` read `status()` first. After a `.cancelled` they read it again: another process id and a `lastExit` other than `.memoryPressure` is one crash, counted in `llm.checkCrashes` under the check key. When either `status()` fails, nothing is counted. Ask taking the memory keeps the process id, and quitting Halo ends the code that counts, so neither counts. At two, Halo stores a failed quick check, "it stopped Halo's model service twice". It stays failed for that revision on that engine; removing an added model and adding it again clears it. This applies to Halo's models too.

**A model that can never fit.** `checkTarget` waits for free memory without end and never throws `notEnoughMemory`. A Qwen4 build that D5 lets through could therefore hold its check, and every check after it, for good, and unload the main model after five idle minutes. Before waiting, the quick check compares `predictedBytes(context: 0)` plus `Admission.margin` with `workingSetBytes`, the most the graphics processor can hold. Above it the result is a failed check: "it needs 24.1 GB of memory and this Mac can give it 22.9 GB". The comparison uses the working set, not the budget, so Qwen3.5-9B on a 16 GB Mac, which runs today when memory is free, is not refused.

### D9. The test is the real work, in small

`HaloCore/ModelTest/` holds the fixtures and the scoring, both pure.

- **Answers, 12 questions.** Six numbered passages in the voice of a person's notes and dictations (sample people are Cameron and Jon). Six questions answered by one passage, three that need two passages or the newer of two, three whose answer is not there. Messages come from `AskPrompt.build` with a fixed date, `en_US` and UTC. An answer is right when it contains each required fact, cites the right passage by `AskCitations`, and contains none of the named wrong facts. An answer to a missing fact is right when it cites nothing and names none of the decoys.
- **Meeting, one conversation of about 9,000 characters.** Six planted tasks and three decoys (a rejected idea, a maybe, something already done). It runs through `MeetingSummaryWriter` with the General template. Counted: planted tasks found with the right owner, and tasks that are not planted.

`ModelTestRunner` in the app sends one request at a time with role `.agent`, the model's spec and temperature 0, so the main model selection does not change. It first sends `activate` for the main model, as summaries do: an idle service otherwise takes the tested model as its selection and would load it again later. Before each request it waits while a meeting records or a reply or a summary is being written. Dictation already pauses the service. Cancel stops the current request, and a partial run is not stored. Leaving Settings does not stop it; quitting does.

Waiting in the app is not enough. While a second model has borrowed the main slot and is writing, `askModel` refuses a question for the main model with "model busy", and the reply fails. Any `.agent` request also shares turns with Ask. So `LLMRequest` gets `isTest: Bool?`. The service runs such a request at background priority, and the two "model busy" guards ignore test jobs, because the load that follows cancels them anyway. The runner gets `.cancelled`, waits, and sends the question again. Three times in a row without anything else running ends the test with "Halo couldn't finish the test."

After a test of a second model, a borrowed main model returns on the next request that needs it, or after five minutes, as with Ask.

Below 16 GB Halo cannot hold a second model, so the button appears only on the main model there.

Results in `llm.modelTests`: counts, seconds, test version, engine, date. Never an answer. A result from another engine or test version is not shown, and the row offers the test again. A snapshot test over the rendered messages fails when the Ask or summary prompt changes, with the instruction to raise `ModelTest.version`.

There is no pass mark. Twelve questions cannot tell two good models apart, and the person already chose the model. The row states the counts; Compare says that a difference of one or two means little.

Alternatives: the Debug gate (`GateProbes`, `Evals/llm-gate`) tests tool calls Ask does not make, and moving it into Release needs an XPC method. Two model judges or a score out of 100 would claim more than this can show.

### D10. Compare shows facts side by side, and one order

Columns: Model, Memory, Speed, Halo's lab, This Mac, and one action. Order: models that fit; among them, tested here first, by right answers plus tasks found minus extra tasks, then by speed; then the rest in today's order (`catalogOrder`). The sentence under the table states the order, so it is not mistaken for Halo's recommendation, which keeps its own block in Settings.

Lab and This Mac results stay in separate columns, because they are different tests. Speeds say "here" or "est." as today.

Artificial Analysis scores are left out. They are for full-precision models, most added models have none, they change over time, and using them in a product needs the publisher's terms checked. They stay in report 16, where they choose Halo's own picks.

### D11. Words about the network

Each action that sends something sits beside the cartouche "Search and Review leave this Mac: huggingface.co." (slice 1: "Review leaves this Mac: huggingface.co."). Opening the sheet, typing and pasting send nothing. Search words, the typed name and results are never logged. Log lines: `model search rows= ms=`, `model search failed reason=`, `model review ok ms=`, `model review refused reason=`, `model test done answers= tasks= extra= ms=`. The service already logs model ids; an added model's id is a public repository name, and the Privacy Policy will say the logs hold it.

Search rows show the name and "48,200 downloads last month". No description, picture or model card is loaded.

### D12. No new shortcut

Everything is reached with Tab. Return is Review, Search or Download, whichever the sheet shows; Escape closes it. `ShortcutAction` and `LibraryShortcuts` do not change.

### D13. The quick check tests what Halo asks of a model today

Stage B fails a chat template that drops tools. Many models people will look for have no tools in their template, Gemma 3 among them, and Ask uses none. They would be refused after a download of several gigabytes. Changes in `QuickCheck`, for Halo's models too:

- The tool renders no longer fail the check. `agent-tools` decides by itself which models can use tools and calls the others "Answers only"; `GateRunner` still scores tools for Halo's picks.
- Every conversation starts with a system message, because Ask and summaries always send one. Stage B did not test that.
- Stage C accepts "OK", "Ok" and "OK.". Another answer, such as "Okay.", still fails.

`Reason.toolsDropped` and the tool fixtures go. Stored results stay valid, because a model that passed the old check passes this one, except one that refuses a system message. Halo's own do not.

## Risks

- **A model loads and passes but writes badly.** The quick check only proves that it runs and stops. The test in slice 3 shows more. Until then the row says "Passed Halo's quick check", no more.
- **Thinking models** may print their reasoning even with thinking off. They fail the quick check (no stop within 16 tokens, or a known mark), after the download. Halo cannot see this in the files.
- **Some templates refuse a system message** (Gemma 2). Ask always sends one, so the quick check fails them (D13), also after the download.
- **One check at a time.** A large model that waits for free memory holds the checks behind it, as today.
- **Hugging Face may change its API.** Replies are decoded strictly and bounded, and a change ends as "couldn't read", not as a wrong file.
- **Shared files.** `LanguageModelCoordinator`, `LLMContract`, `ModelManager`, `AskRunner` and `AskSession` are also edited by `agent-tools`, `engine-speed` and `agent-memory`. Keep the edits to D6 small and merge slice 1 early.
- **Memory estimate.** It is usually too high: sliding-window and linear-attention models need less, so some that would fit are refused. It leaves out fixed state (50 to 65 MB for Halo's own models). The service's own admission still guards every load.

## Build order (2026-12-19)

`../BUILD-ORDER.md` joins the 15 plans. Where it changed this one:

- **Place.** slices 1, 2: wave 4, branch `feature/models-add`; slices 3, 4: wave 5, branch `feature/models-test`.
- **`engine-speed` slices 1 and 2 and `agent-tools` slices 1 to 3 are merged before slice 1 here.** The added model goes through `loadEarly` (1.15), and tests leave kept prompt states alone (3.4).
- **The tools line of the lab results** comes from `engine-speed` 4.7, after slice 4 here.
- **An added model is not in `agent-tools`' `AgentOffer.writers`,** so Ask gets no tools that write with it and its row says "Answers only".

## Lead decisions 2026-12-21

Slices 1 and 2 were built while `ask-engine` and `agent-notes` held the engine contract, `LanguageModelCoordinator` and Ask. Each choice below says what would change it.

- **L1. Added models have their own owner.** `AddedModels` keeps the list, registers it with `ResourceCoordinator` and runs the checks. It is not in `LanguageModelCoordinator.specs`, because that list decides the main model and Ask's choices, and neither the service nor Ask takes a model the registry does not name yet. So no added model can become the main model by itself, and none is offered as one. When 1.6, 1.9, 1.14 and 1.15 are in, the coordinator reads the list and the row gets Use as Main Model....
- **L2. The offer is off until something can use an added model** (lead decision of 2026-12-22; it was on until then). Nothing in Halo can use one yet, so `AddModelOffer.isEnabled` is false: Settings › Models shows no Add a Model..., nobody can search or review, and no request for either is made. The code, its tests and its snapshots stay. A model that was added keeps its row and its Remove. The Privacy Policy, the Terms, Settings › Privacy, the website, `README.md` and `docs/features.md` describe the build, so they name the search only as planned or not at all, and `AddedModelsTests` fails when the constant and those in the app disagree. Task 1.29 turns it on after the tasks of L1; the sentences it needs were written and are in commit 11bc8affff.
- **L3. A crash is a dropped connection.** D8 counts process ids, which needs the contract. A check that ends `cancelled`, a connection that is gone a second later, and a last exit other than memory pressure say the same: the service writes its last exit only for memory pressure. If another call has already opened a new connection, the crash is missed and the next one counts. `processID` replaces this when 1.6 lands.
- **L4. A check that lacks memory does not hold the others.** The app keeps the bytes the service asked for and asks again only when that much is free, looking every 30 seconds. More than the graphics working set, with the 1 GB margin, is a failed check with both figures.
- **L5. Three live repositories were read on 2026-12-21** (task 1.3). A name that does not exist answers 401; a gated model answers 200 with `gated: "manual"`; an old name answers 307 to the new one; a settings file answers one 307 to a cache address on huggingface.co. All four are as D4 expected. A search also returns picture models and models of other formats that carry the `mlx` tag; the review refuses them.
- **L6. A stranger's numbers are bounded.** Counts in `config.json`, file sizes, paths and the license text are checked before they are multiplied, joined or shown. A count no model has reads as "can't tell how much memory", a path that is not one plain file inside the install directory as "can't check this model's files".
- **L7. The popular Gemma 3 builds with pictures are refused.** First for their weight index (L12). A build with a current index is refused next, because its `text_config` states no head counts and Halo cannot size it (D4). Reading the engine's defaults for that type would change the second.
- **L8. Two more reasons.** "Couldn't reach Hugging Face. Check your connection and try again." for no connection, and "Halo couldn't read Hugging Face's answer. Try again later." for a reply Halo does not understand. D4 had neither.
- **L9. Too large is a review, not a refusal.** The page shows what the model is with both figures and no Download, so a person learns which size to look for.
- **L10. An added model says who published it.** The row begins "Added by you from example-labs", because two publishers often use the same model name.

After the audit of 2026-12-22:

- **L11. A plus in the Hub's next link is a space.** Hugging Face writes its `Link` header with form encoding, so the words someone searched for come back as `qwen+coder`, and a literal plus as `%2B`. Read any other way, the cursor check refused every search of two or more words that has a second page. A link that still does not match the query ends the search, as before.
- **L12. A stale weight index has its own sentence.** 8 of the 60 most downloaded mlx-community picture models keep the index of the model they were made from, and it names files the repository does not have. They are MLX models, so "Look for an MLX version" was wrong advice. Halo still refuses them: with several weight files and a wrong index it would have to guess which belong together. Taking `model.safetensors`, or one complete numbered set, would change it, after a load on the GPU.
- **L13. The download notice of a language model says "<name> is downloaded."** It said that the model is ready and that dictation runs on this Mac, before the check had run and about a model dictation never uses. This covers Halo's own language models too.
- **L14. A model Halo comes to offer leaves the list.** At the same revision both rows would share one folder, and removing either would delete the other's files. The record is dropped at launch and the files belong to Halo's own row. At another revision both rows stay, because their folders differ.

## Review

An independent review on December 19 checked this plan against `feature/engine-qwen4` (1b0209862) and the old branch by reading. Nothing was built or run and no network was used.

Confirmed: the six registry-only lookups in `LanguageModelCoordinator` and the two in `ModelManager.askModel`; run-time registration and the paused queue; check keys by revision and engine; the old review's refusal of `quantization_config`, and that key in all four installed mlx-community models; its missing `Accept-Language`; the download host list, which covers any public repository; Halo's order of choice in `MainModelSelection`; Delete Downloaded Models working from `specs`.

Changed, with the reason:

1. **Crash limit (D8).** It relied on `lastExit == .crash`, which nothing writes, so it would never have counted. It now compares process ids.
2. **A model that never fits (D8).** The plan expected `notEnoughMemory` from the quick check. `checkTarget` waits forever instead, so one large Qwen4 build could block all later checks.
3. **Quick check (D13, new).** It would have refused every model whose template has no tools, after the download, and never tested the system message Ask sends.
4. **Ask during a test (D9).** A question could fail with "model busy". The service now lets every other request go before a test, and the test no longer leaves its model selected in the service.
5. **Cancelled downloads (D7).** An added model in phase `missing` had no row, so it could be neither removed nor downloaded until Compare shipped. Its presence also hid Halo's recommended download.
6. **Names (D3).** Ask's reply mark and the summary's model name would have shown the 40-character commit.
7. **Review before download (D4).** One API request instead of two. 401 means "not found" for a typing error. `chat_template.json` is read. A missing `max_position_embeddings` passes. Extra weight files are left out. `gpt_oss` is refused before the download, not after. An unusual license field cannot fail the review.
8. **Tests.** "Within 5% of the 4B's catalog geometry" could not pass: the files are 28% larger than the text weights, which makes the total about 11% higher. The test now compares the KV figure exactly and bounds the difference.
9. **Legal text.** Added the sentences the plan missed: the planned-releases line that promises model search later, the Offline sentence in the Terms, the line about what leaves the Mac in both documents and in Settings › Privacy.

Open: Hugging Face's live replies (task 1.3), and how well the 12 questions separate models (task 3.9). Neither blocks the start.
