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

### Requirement: A check without memory ends
With no model loaded, a quick or speed check SHALL wait at most 15 s for memory and then end with `notEnoughMemory`. A question that waits for it SHALL end with that error. Halo SHALL NOT record the check as failed, SHALL run the other due checks, and SHALL run the refused check again by itself after at least 30 s. It SHALL NOT change the owner's choice.

#### Scenario: Too little memory after an engine update
- **WHEN** Qwen3.6 is chosen but unchecked, no model is loaded, and other programs hold the memory
- **THEN** the question says that there is not enough memory, the 4B and the 9B are checked, and Qwen3.6 stays chosen

#### Scenario: Memory comes back
- **WHEN** a meeting summary waits for the refused check and the memory is free again
- **THEN** the check passes at its next try and the summary is written

### Requirement: A question does not wait for a check without end
A question SHALL wait at most 2 minutes for the check of an installed model and then say that Halo is still checking it. While memory pressure keeps that check from being sent, it SHALL end after 30 s with the memory error instead. A memory warning SHALL NOT pause a check that has loaded its own model.

#### Scenario: A slow, healthy check
- **WHEN** the check of the model that a question waits for takes 60 s
- **THEN** the same question is answered

#### Scenario: The service ends the check for another load
- **WHEN** the check ends that way and passes when it runs again after 30 s
- **THEN** the same question is answered

#### Scenario: A check that hangs
- **WHEN** the check has not ended 2 minutes after the question began to wait for it
- **THEN** the question says that Halo is still checking the model, and offers Try Again

#### Scenario: Another model's check is ahead
- **WHEN** another model's check is still running after 2 minutes
- **THEN** the question says that Halo is still checking its model, and does not mention memory

#### Scenario: A memory warning
- **WHEN** the owner asks a question for an unchecked model while macOS reports a memory warning
- **THEN** the question says after 30 s that there is not enough memory, and the check runs by itself after the warning

#### Scenario: The check's own load brings the warning
- **WHEN** a memory warning comes while a check runs on the model it loaded
- **THEN** the check finishes and its model is unloaded, while other background work waits

### Requirement: A check gives way to another load
Before the service loads a main or second model, it SHALL end a running check that loaded its own model, wait until that model is released, and test the free memory again. When the model no longer fits, an activation SHALL be answered as queued and SHALL NOT unload the main model for it. A check that waits for memory SHALL use its model when that model is loaded meanwhile.

#### Scenario: A summary during a check
- **WHEN** a meeting summary asks for its model while a check still reads another model's weights
- **THEN** the check ends, only one of the two models is in memory at any time, and the check is due again
