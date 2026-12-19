# Spec Delta: llm-service

## ADDED Requirements

### Requirement: Lookup table rows are read before GPU work
For a model whose lookup tables stay in the weight file, the service SHALL read the rows a prefill step needs from disk before it submits that step's GPU work, and SHALL check cancellation, the dictation guard and preemption again between the two.

#### Scenario: Key press during a read
- **WHEN** the dictation guard is taken while a prefill step's rows are read
- **THEN** the step submits no GPU work until the guard is released

#### Scenario: Models without lookup tables
- **WHEN** a Qwen3.5 or Qwen3.6 model prefills
- **THEN** each step has one boundary check, as before

### Requirement: An engine update keeps the chosen model
When the quick checks of the installed models are due again after an engine update, Halo SHALL check the model a question waits for first, then Ask's chosen model, then the main model. Ask SHALL wait for the chosen installed model instead of answering with another one, and the check it waits for SHALL also run in Low Power Mode.

#### Scenario: Qwen3.6 in use before the update
- **WHEN** Halo starts after the update on a 48 GB Mac with the 4B, the 9B and Qwen3.6 installed and Qwen3.6 as the main model
- **THEN** Qwen3.6 is checked first, Ask answers with it, and all three stay installed

#### Scenario: A question in Low Power Mode
- **WHEN** the owner asks a question while Low Power Mode is on and Qwen3.6 has no check on this engine
- **THEN** only Qwen3.6's quick check runs, and then Ask answers
