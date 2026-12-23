# Spec Delta: llm-service

## Purpose

Defines how `HaloLLM.xpc` loads, schedules, admits, sheds and reports local language models, the typed contract the app uses, how the service yields to dictation, and what it may log.

## ADDED Requirements

### Requirement: Typed LLM contract
The language model service SHALL export a typed XPC protocol, defined in `HaloCore`, that extends the service ping with `status`, `activate`, `generate`, `cancel`, `setDictationGuard`, `quickCheck`, `speedCheck`, `unload` and the Debug-only `simulatePressure` (whose Release body does nothing but log a code), exchanging JSON-encoded `HaloCore` values. Models SHALL be named by a `Codable` `ModelSpec`; no file path SHALL cross XPC.

#### Scenario: Ping still answers
- **WHEN** the app's launch diagnostic pings the language model service
- **THEN** the service replies with its kind, version, build and process id as before

#### Scenario: A generation round trip
- **WHEN** the client activates an installed tier default and sends an `agent` request with one user message
- **THEN** the reply carries the generated text, a finish reason, and statistics naming the model id, prompt and generated token counts, prefill and decode tokens per second and peak bytes

### Requirement: Interrupted calls end as cancelled
An interruption of the service connection during a call SHALL reach the caller as `cancelled`.

#### Scenario: Service exits during a generation
- **WHEN** the service exits while a `generate` call is in flight
- **THEN** the client returns that call with finish `cancelled` instead of waiting

### Requirement: Role-based requests
A generation request SHALL name a `HaloCore.ModelRole`: `rewrite` and `agent` SHALL run as interactive work, and `notes` and `embeddings` as background work. A request for `embeddings` SHALL be refused with `unsupportedRole` until an embedder ships, and a request for `cleanup` until a generic cleanup profile ships.

#### Scenario: Embeddings are not served yet
- **WHEN** a request with role `embeddings` arrives
- **THEN** the service replies `unsupportedRole` and loads nothing

### Requirement: Thinking is always off for Qwen renders
Every chat render for the Qwen3.5 and Qwen3.6 tier defaults SHALL pass an explicit thinking preference of off, and generated text SHALL never contain reasoning delimiters.

#### Scenario: No reasoning text
- **WHEN** an `agent` request asks the 4B tier default to reply with exactly the word OK
- **THEN** the reply is "OK", it stops on a stop token within 16 tokens, and it contains no `<think>` text

### Requirement: Verified local loading only
The service SHALL compute a model's install directory from its `ModelSpec` and the shared store location, SHALL check the verified stamp of every manifest file before every load (first request, switch, quick check, speed check and borrow return), SHALL run a full SHA-256 verification when a stamp is missing or does not match, and SHALL never download or read a model from any other location. The tokenizer SHALL be built only from the verified local directory.

#### Scenario: Stamp mismatch
- **WHEN** a weight file's modification time no longer matches its stamp
- **THEN** the service verifies every file's SHA-256 before loading, and a digest mismatch leaves the model unloaded with an integrity error

#### Scenario: Matching stamp
- **WHEN** every file of an installed model matches its stamp
- **THEN** the service loads it without hashing its weights

#### Scenario: Integrity failure during a switch
- **WHEN** a switch targets a model whose weight bytes changed and whose digest no longer matches
- **THEN** the switch is refused with an integrity error and the previous main model is resident again

#### Scenario: No network from the service
- **WHEN** the tokenizer bridge builds a tokenizer from a fixture folder in a test with no network available
- **THEN** it succeeds

### Requirement: Halo's bounded loader
The service SHALL load weights with Halo's own loader: create the model from `config.json`, run sanitize over unevaluated placeholders built from validated safetensors headers, read only surviving tensors with `pread` on Halo-owned threads in chunks of at most 32 MiB into page-aligned buffers wrapped as MLX arrays, check the dictation guard between chunks, apply per-layer quantization and verify every parameter on update.

#### Scenario: Vision tensors are never read
- **WHEN** the 4B tier default (a VLM checkpoint) loads
- **THEN** no byte range of a tensor that sanitize drops is read

#### Scenario: Parity with the library loader
- **WHEN** the opt-in real-model suite loads each installed tier default that admission allows with Halo's loader, releases it, then loads it with mlx-swift-lm's `loadWeights`
- **THEN** every parameter has the same shape, dtype and SHA-256 of its bytes in both loads

#### Scenario: Key-down during a load
- **WHEN** the dictation guard becomes held while a load is reading weights
- **THEN** each loader thread completes at most its current 32 MiB chunk, or the one use of a tensor it had started, and then waits until the guard is released

### Requirement: Zero-copy weight buffers
The loader SHALL wrap each page-multiple tensor buffer without a copy. A tensor whose length Metal does not accept without a copy SHALL be copied at most once, on the loader thread.

#### Scenario: Odd-length tensor
- **WHEN** the GPU spike wraps a 4 MiB + 6 byte tensor and Metal declines the no-copy buffer
- **THEN** the array still evaluates correctly and the spike records that this length is copied

### Requirement: Loader safety
The loader SHALL validate every safetensors header before MLX reads the file, SHALL refuse a model whose sanitize step computes a tensor, and every MLX call on the service path SHALL run inside `withError`. Background loads SHALL use 2 threads at QoS utility and owner-initiated loads 4 threads at QoS userInitiated.

#### Scenario: Malformed header
- **WHEN** a safetensors header declares a span that extends past the end of its file
- **THEN** the load fails with an integrity error before MLX reads the file

#### Scenario: Computed tensor
- **WHEN** a model's sanitize step stacks per-expert weights into a new tensor
- **THEN** the load is refused with "needs an MLX conversion"

### Requirement: One model owner at a time
Every path that touches a model (generation, switch, unload, the checks, the borrow return and critical pressure) SHALL run under one scheduler token (critical pressure waits for it 300 ms at most, see the shedding ladder); a path that changes the model SHALL first cancel or preempt the job holding the token and wait for its step boundary.

#### Scenario: Unload during a gate wait
- **WHEN** a background job is parked on a held dictation guard and `unload` and then `activate` arrive
- **THEN** the job ends `cancelled` or resumes on a loaded model, and never runs against a released model

### Requirement: XPC transaction while holding work
The service SHALL hold an XPC transaction while a model is resident or a job is queued, and SHALL end it when neither remains, so launchd never idle-exits it with a model in memory and may idle-exit it after an unload.

#### Scenario: Unload ends the transaction
- **WHEN** the only resident model is unloaded and no job is queued
- **THEN** the service ends its transaction

### Requirement: One resident main model
The service SHALL keep at most one main model resident. When nothing is resident and no load is requested, choosing a main model SHALL record the selection and reply `selected`, and the model SHALL load on the first request that needs it.

#### Scenario: Selection without a load
- **WHEN** the owner chooses a main model while no model is resident
- **THEN** the service replies `selected` and loads it only when the first request arrives

### Requirement: Switch transaction with rollback
A switch SHALL refuse an unsupported architecture or a malformed spec; preempt a background job at its next step boundary; check admission; wait while the dictation guard is held; stamp-check and unload the previous model and clear MLX's cache; then stamp-check, load and warm up the new model. If the new model fails to load, the service SHALL reload the previous one and report the reason.

#### Scenario: Failed load rolls back
- **WHEN** a switch from the 4B to the 9B fails while loading the 9B
- **THEN** the 4B is resident again and the reply is `refused` with the failure reason

### Requirement: Admission against free memory
Before every load and every generation the service SHALL compare free plus inactive memory from the kernel's VM statistics with the job's predicted peak plus a margin of 1 GiB (0.5 GiB on Macs with less than 16 GiB of memory), and SHALL queue the job when the memory is not there, reporting the bytes needed and free.

#### Scenario: Not enough memory
- **WHEN** a load's predicted peak plus the margin exceeds free plus inactive memory
- **THEN** nothing is loaded and the status reports `queued` with the needed and free byte counts

### Requirement: Beside or borrow is an admission outcome
A second model SHALL stay resident beside the main model only when both fit the LLM budget at their job contexts plus the margin and admission passes. Otherwise, on Macs with 16 GiB or more, it SHALL borrow the main slot, and the main model SHALL return on a main-slot request or after 5 minutes without a request for the borrowing model. Below 16 GiB a second model SHALL be refused.

#### Scenario: Borrow and return
- **WHEN** a second model that does not fit beside the main model is activated on a 16 GB Mac and then receives no request for 5 minutes
- **THEN** it replaces the main model while in use, and afterwards the main model is resident again

#### Scenario: Background checks never borrow
- **WHEN** a downloaded model's quick check is due on a 16 GB Mac and it does not fit beside the resident main model
- **THEN** the check never borrows the main slot while it is in use: it waits until the main slot has been idle for 5 minutes or is empty, may then unload the idle main model, and that model loads again on the next request

#### Scenario: A request arrives during such a check
- **WHEN** an `agent` request arrives while a check that unloaded the idle main model is running
- **THEN** the check ends cancelled and its model is unloaded, the main model loads and the request completes, and the app runs the check again later

### Requirement: Interactive work preempts background work
One job SHALL run on the GPU path at a time. Prefill SHALL run in steps and decode one token per step. An interactive request SHALL preempt a running background job at its next step boundary; the background job SHALL keep its KV cache and resume after interactive work drains. Within a priority class, jobs SHALL run in arrival order.

#### Scenario: Preemption at a boundary
- **WHEN** an `agent` request arrives while a 16k-token `notes` prefill is running
- **THEN** the notes job stops after its current step, the agent request completes, and the notes job resumes from where it stopped and completes

### Requirement: Closed-loop background step sizing
Background prefill steps SHALL be `clamp(80 ms / EWMA of ms per token, 16, 512)` tokens per job, halved for the next step after a step over 120 ms or a rise in thermal state, and seeded by a per-chip calibration for each model and engine version that discards a warm-up pass. Interactive prefill SHALL use 512-token steps. Each step SHALL emit one `latency` signpost.

#### Scenario: A slow step halves the next
- **WHEN** a background step takes 150 ms
- **THEN** the next step's token count is half of what the EWMA rule alone would give, and never below 16

### Requirement: Dictation guard gates GPU work
While the dictation guard is held, the service SHALL submit no new GPU work: prefill and decode stop at the next step boundary, a load's warm-up and calibration stop before their next step, loads wait between chunks, and the quick and speed checks pause without failing. The service SHALL release a held guard only on a release message, on the connection's invalidation, or after missing two heartbeats (45 s with no guard message), with a log notice.

#### Scenario: Key-down during decode
- **WHEN** keyDown arrives while a background `notes` job is decoding
- **THEN** no further token is generated until 1 s after the settled event, and the job then continues

#### Scenario: A load cancelled while the guard is held
- **WHEN** a request whose lazy load is calibrating is cancelled while the guard is held
- **THEN** the request ends `cancelled` and no further load, warm-up or calibration step runs, before or after the guard is released

#### Scenario: Long hands-free dictation
- **WHEN** a hands-free dictation stays open for 10 minutes while the connection is live
- **THEN** the heartbeats keep the guard held in the service for the whole 10 minutes

### Requirement: Guard forwarding never launches the service
The app's `ResourceCoordinator` SHALL hold the one dictation guard, from each `DictationSignal` keyDown until 1 s after its settled event, with no elapsed-time release. The app SHALL send the guard to the service only over a live connection: as the first message of each new connection, on every transition, and as a heartbeat every 20 s while held.

#### Scenario: Key-down with no service running
- **WHEN** keyDown arrives while `HaloLLM.xpc` is not running
- **THEN** no XPC message is sent and the service is not launched

#### Scenario: Unmatched settled
- **WHEN** a settled event arrives for a session that never had a keyDown
- **THEN** the guard state does not change

### Requirement: MLX memory limits
The service SHALL set MLX's cache limit by memory size (256 MiB below 32 GiB, 512 MiB at 32 GiB, 1 GiB at 48 GiB and above), SHALL clear the cache after any request whose prompt exceeded 8,000 tokens and after every unload, and SHALL leave MLX's wired limit at 0 whenever no generation is running.

#### Scenario: Cache limit on the dev Mac
- **WHEN** the service starts on a 48 GB Mac
- **THEN** MLX's cache limit is 1 GiB and its wired limit is 0

### Requirement: Shedding ladder
The service SHALL observe normal, warning and critical memory-pressure events. On a warning it SHALL clear MLX's cache and pause background jobs until pressure has been normal for 10 s. On a critical notice it SHALL cancel all work, unload (or, when a load that cannot stop still holds the scheduler token after 300 ms, leave the unload to the exit), record the reason, end its transaction, let pending replies drain for 300 ms and exit; the next request SHALL relaunch it.

#### Scenario: Critical pressure
- **WHEN** the service receives a critical memory-pressure notice with a model resident
- **THEN** in-flight requests reply `cancelled`, the process exits, and after the next request the status reports `lastExit` as memory pressure

#### Scenario: Warning pressure
- **WHEN** the service receives a warning notice while a background job runs
- **THEN** MLX's cache is cleared and the job pauses at its next step until memory pressure has been normal for 10 s

#### Scenario: Back to normal
- **WHEN** a normal event follows a warning
- **THEN** paused background work resumes 10 s later

### Requirement: Quick check after download
After a language model download verifies, the app SHALL ask the service to run the quick check (template renders with thinking off, tool names present, turn-end token in the stop set, a load within admission, a protocol smoke test with no leaked special or reasoning text) as background work. A model that fails it SHALL NOT become the main model.

#### Scenario: Quick check failure blocks the switch
- **WHEN** a model's quick check fails because its output contains `<think>`
- **THEN** its row states the failure, it is never activated as the main model, and its Use as Main Model button is absent

### Requirement: Speed check
After the quick check passes, the service SHALL load the model, discard a warm-up pass, run three repetitions (two when one exceeds 10 s) of a 2,048-token prefill at step 512 and a 128-token greedy decode, report median rates, spread, load time, load rate and peak bytes keyed by model, engine version and power class, and then unload the model when nothing else uses it.

#### Scenario: Measured speed replaces the estimate
- **WHEN** a speed check completes for an installed model
- **THEN** its row shows seconds per answer followed by "here" instead of "est."

### Requirement: Logging privacy and signposts
The service SHALL log only ids, enum codes, byte counts, token counts and durations, and SHALL never log prompt or output text or the length of user text. It SHALL emit `latency` signposts named `verify`, `modelLoad`, `warmUp`, `llmStep` and `llmFirstToken`.

#### Scenario: Debug prompt
- **WHEN** a Debug build is launched with `-HaloLLMPrompt` and an output file
- **THEN** the log shows the model id, load milliseconds, prefill and decode tokens per second and peak bytes without the prompt or reply, and the reply text appears only in the output file
