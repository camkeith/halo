# Spec Delta: llm-service

## ADDED Requirements

### Requirement: Ask prompts continue from an earlier prompt's cache
For Ask requests, the service SHALL start prefill after the longest kept prefix that the new prompt repeats exactly, token by token. It SHALL keep the state after the whole last prompt and the state after the part two prompts had in common. The last prompt token SHALL always be decoded. A prompt that repeats no kept prefix SHALL be prefilled whole.

#### Scenario: The next step of a turn
- **WHEN** an Ask request's prompt starts with all the prompt tokens of the one before it
- **THEN** only the tokens after them are prefilled

#### Scenario: Another question
- **WHEN** two Ask prompts in a row share a system prompt and tools, and a third one repeats them
- **THEN** the third prompt is prefilled from the end of the shared part

#### Scenario: Changed text
- **WHEN** a token inside a kept prefix differs in the new prompt
- **THEN** that prefix is not used

### Requirement: Kept prompt caches give way to memory
Kept caches SHALL live only in the service's memory and only as long as their model. Admission SHALL reserve memory for them, and when they do not fit beside a request they SHALL be dropped before the request waits. A memory warning SHALL drop them.

#### Scenario: Memory is short
- **WHEN** an Ask request fits in free memory but not together with the kept caches
- **THEN** the caches are dropped, and the request runs without keeping new ones

#### Scenario: Memory warning
- **WHEN** macOS reports memory pressure
- **THEN** the kept caches are dropped, and the next Ask prompt is prefilled whole

### Requirement: No GPU work ahead of a step boundary
Decode SHALL NOT submit a step's GPU work before the dictation guard, cancellation and preemption were checked for that step. It MAY build the step's graph earlier on the CPU.

#### Scenario: Key press during decode
- **WHEN** the dictation key goes down while a decode step runs
- **THEN** the key press waits for that step at most
