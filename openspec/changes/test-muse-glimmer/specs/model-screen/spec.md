# Spec Delta: model-screen

## ADDED Requirements

### Requirement: A model is screened before it is ported
Halo's maintainers SHALL be able to run the gate's Ask tasks and meetings on a language model that Halo's engine cannot load, outside the app, on their own Mac. The screen SHALL use the fixtures, the prompts and the scoring rules of the gate. It SHALL be opt-in and SHALL NOT run in CI.

#### Scenario: A prompt of the gate changes
- **WHEN** a system prompt in `GateProbes.swift` differs from the copy in the screen
- **THEN** the screen's self-test fails and names the prompt

#### Scenario: The control is off
- **WHEN** a model that Halo's own gate has scored falls below its bar in the screen, by the rule written down before the run
- **THEN** the screen marks the whole run as not usable, and no other model's result from it is published

#### Scenario: One bad run of the control
- **WHEN** the control reaches its bar for notes in two of three runs
- **THEN** the control passes, and all three runs are published

### Requirement: Only pinned files, and no code from a model
The screen SHALL load a model only from files whose sizes and SHA-256 values match its pin, and SHALL NOT run code that comes with a model. After the download it SHALL NOT use the network. It SHALL NOT write into Halo's model store.

#### Scenario: A file differs
- **WHEN** one file has another SHA-256 than the pin
- **THEN** the screen stops before it loads anything and names the file

### Requirement: Reasoning counts
For a model that reasons before it answers, the screen SHALL count reasoning tokens apart from the reply, SHALL include their time in every time it reports, and SHALL treat reasoning text in an answer as a failure.

#### Scenario: Reasoning does not end
- **WHEN** a step reaches the limit for reasoning without an answer
- **THEN** the task fails, and the result says that the limit was reached

#### Scenario: A fast step and a slow task
- **WHEN** one computed step is under the target and a whole measured task of several steps is not
- **THEN** the result gives both times under different names and does not call the model fast enough

### Requirement: A screen never changes a recommendation
A screen's result SHALL NOT enter the bundled catalog or change the model Halo recommends. The bars SHALL be written down before the run, and the result SHALL be published whether they are met or not.

#### Scenario: A model passes every bar
- **WHEN** a screened model meets all bars
- **THEN** the next step is a proposal for a port, and the catalog and the tiers stay as they are
