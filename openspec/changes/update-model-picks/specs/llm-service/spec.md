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
