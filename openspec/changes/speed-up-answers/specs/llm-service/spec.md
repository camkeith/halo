# Spec Delta: llm-service

## ADDED Requirements

### Requirement: Ask prompts continue from an earlier prompt
For Ask requests, the service SHALL start prefill after the longest kept prefix that the new prompt repeats exactly, token by token. It SHALL keep the state after the last whole prefill step of the last prompt and the state after the whole steps two prompts had in common. The last prompt token SHALL always be decoded. A prompt that repeats no kept prefix SHALL be prefilled whole.

#### Scenario: The next step of a reply
- **WHEN** an Ask prompt starts with all the prompt tokens of the one before it
- **THEN** only the tokens after that prompt's last whole step are prefilled, in the steps a full prefill takes there

#### Scenario: Another question
- **WHEN** a new question shares the system text and tools of the question before it
- **THEN** the question after that one is prefilled from the last whole step within the shared part

#### Scenario: A new chat after an unrelated one
- **WHEN** no kept prefix matches a prompt
- **THEN** it is prefilled whole, and its last full step is kept for the next question

#### Scenario: Changed text
- **WHEN** a token inside a kept prefix differs in the new prompt
- **THEN** that prefix is not used

### Requirement: Kept prompt states lie on whole steps
Every kept state and every stop SHALL lie on a whole prefill step from the start of the prompt. A prompt that continues from a kept state SHALL be read in the same steps as a full prefill of it. Requests whose steps are sized as they go SHALL keep and use no state. At temperature 0, the tokens produced SHALL match those of a full prefill in the unit test, the latency bench and the gate before the change ships.

#### Scenario: The question after a turn
- **WHEN** a new question on Qwen4 shares 992 tokens with the turn before it and continues from the kept state after 512 tokens
- **THEN** it reads the next 502 tokens in one step, as a full prefill does, and gives the same tokens

### Requirement: Kept prompt state is short-lived and in memory only
Kept state SHALL exist only in the service's memory. It SHALL be dropped five minutes after the end of the last Ask request that began to read its prompt with it (one that replied, one that was stopped while it read and one that failed there all count), at a memory warning, before another language model loads, and with its model. A draft SHALL not extend the five minutes, and neither SHALL a question that ended before it read its prompt or one that was asked before the last removal of text. Halo SHALL never write it to disk or log it.

#### Scenario: Idle
- **WHEN** five minutes pass after an Ask question that Halo began to read ended, and it has begun to read no other since
- **THEN** no kept state remains and the model stays loaded

#### Scenario: A question waits
- **WHEN** a question waits, for its turn or behind a long dictation, and five minutes pass after the last question that was read ended
- **THEN** the kept state is dropped all the same; a question already being read keeps nothing, and one still waiting for its turn reads its whole prompt

#### Scenario: A draft without a question
- **WHEN** Cameron types a draft four minutes after the last reply and sends nothing
- **THEN** the kept state is dropped one minute later

#### Scenario: A question stopped while it is read
- **WHEN** Cameron asks four minutes after the last reply and presses Stop while Halo reads the question's prompt, so no reply is written
- **THEN** the five minutes start again when the question ends, and what is kept is dropped five minutes later

#### Scenario: A question stopped before its turn
- **WHEN** Cameron asks four minutes after the last reply and presses Stop while the question still waits for its turn
- **THEN** that question read nothing, so the kept state is dropped one minute later all the same

#### Scenario: A question from before a removal ends late
- **WHEN** Jon deletes a note while a long answer is written, asks something in another chat and gets its reply, and the long answer ends three minutes later
- **THEN** what the newer question left is dropped five minutes after that question ended

#### Scenario: Memory warning
- **WHEN** macOS reports a memory warning
- **THEN** the kept state is dropped, and a prompt that is being read puts nothing back

#### Scenario: Another model
- **WHEN** Ask switches to another model, or the same model is loaded again
- **THEN** the kept state of the model before it is not used

### Requirement: Removed text leaves the kept prompt state at once
All kept state SHALL be dropped as soon as text that Ask may have read is deleted, trashed, redacted, forgotten, hidden or edited away. A prompt read from the library before that SHALL neither use nor leave any. Turning off Use memory and withdrawing approved web results SHALL count as hiding text. The signal SHALL carry no text and no id. A signal that a running service does not confirm SHALL not be ignored. A service that starts later SHALL be told the count before any question.

#### Scenario: Forgotten text
- **WHEN** Cameron erases a note that the last reply had read, or moves it to Trash
- **THEN** no kept state remains, also when a reply that had read the note is still being prepared

#### Scenario: A sentence taken out of a note
- **WHEN** Cameron deletes a sentence from a note that the last reply had read
- **THEN** no kept state remains

#### Scenario: An answer grows
- **WHEN** a reply is being written and saved once a second
- **THEN** kept state remains, because nothing was removed

#### Scenario: A note goes while a question is prepared
- **WHEN** a question has read the library and waits for its model, and Cameron deletes a note meanwhile
- **THEN** that question neither uses nor leaves any kept state

#### Scenario: The service starts after the removal
- **WHEN** the service has ended, Cameron deletes a note, and a question that had read the library before that starts the service again
- **THEN** the service hears of the removal first, and the question leaves no kept state

#### Scenario: Web results are withdrawn
- **WHEN** Cameron turns off Web, or changes the search provider, after an answer that used web excerpts
- **THEN** no kept state remains

#### Scenario: Use memory is turned off
- **WHEN** Memory is offered and Cameron turns off Use memory
- **THEN** no kept state remains

#### Scenario: The service does not confirm
- **WHEN** the service is running and does not confirm the signal
- **THEN** the app sends it again, and then unloads the models

### Requirement: Kept prompt state gives way to other work
Admission SHALL reserve memory for kept state. When a request, a language model or the search model does not fit, the kept state SHALL be dropped first, before anything waits, is evicted or is refused. It SHALL not influence which model is chosen.

#### Scenario: Memory is short
- **WHEN** an Ask request fits in free memory but not together with the kept state
- **THEN** the kept state is dropped and the request runs without keeping new state

#### Scenario: The search model needs the room
- **WHEN** a question's search by meaning fits in memory only without the kept state
- **THEN** the kept state is dropped and the search runs by meaning

### Requirement: No GPU work ahead of a step boundary
The service SHALL not submit a step's GPU work before cancellation, the dictation guard and preemption were checked for that step. It MAY build the step earlier on the CPU.

#### Scenario: Key press during decode
- **WHEN** the dictation key goes down while a decode step runs
- **THEN** the key press waits for that step at most

#### Scenario: Key press during the last prefill step
- **WHEN** the dictation key goes down while the last prefill step runs
- **THEN** that step ends with its copy of the state, and no further step starts until the guard opens

### Requirement: Dictation comes before mapping weights
While a language model loads, the service MAY use each tensor it has read once on the GPU, so that macOS maps it before the first step. It SHALL check the dictation guard before each such use. A lookup table that stays in its file SHALL never be used on the GPU.

#### Scenario: Key press during a load
- **WHEN** the dictation key goes down while weights are read
- **THEN** each loader thread finishes at most the chunk or the use it had started, and waits until the guard opens

#### Scenario: A model with lookup tables
- **WHEN** a Qwen4 build loads
- **THEN** its n-gram tables are neither read nor used on the GPU

### Requirement: Shipped builds omit the engine's debug checks
Every build that ships (the Release, Distribution and App Store configurations) SHALL define `NDEBUG` for C and C++ targets, and the build script SHALL refuse one that does not. In Debug, MLX's C and C++ targets SHALL keep their checks, except in a build made to measure (`make catalog`, `make llm-latency`).

#### Scenario: The archives
- **WHEN** the Distribution app or the App Store edition is archived
- **THEN** its compile commands for MLX contain `NDEBUG`

#### Scenario: A flag that is missing or different
- **WHEN** a shipping build is started without the definition, twice with it or with another value
- **THEN** it stops before the compiler runs
