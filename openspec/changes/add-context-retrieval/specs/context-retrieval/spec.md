# Context retrieval

## Purpose

Find local evidence by wording, meaning and time while preserving the owner's scope, source history and deletion choices.

## ADDED Requirements

### Requirement: Scoped evidence

Ask, Quick Ask and read-only `search_memory` SHALL combine lexical and semantic matches for eligible current evidence, preserve source provenance, restrict both searches to the selected scope and return bounded pages of dated passages. Each passage SHALL identify its speaker or note path when available and carry a citation ID bound to the returned source, version and span.

#### Scenario: Paraphrase inside a folder

- **WHEN** a question about costs matches a budget section inside the chosen folder and a stronger match outside it
- **THEN** the eligible budget passage can appear and its citation opens that section
- **AND** every page excludes the outside match

#### Scenario: Chat scope

- **WHEN** the question matches the active chat, a previous Halo reply and an owner's message in another eligible chat
- **THEN** only the other chat's owner-authored evidence is eligible among these matches

#### Scenario: Mixed source summary

- **WHEN** a summary combines owner text with an imported third-party instruction
- **THEN** the retrieved evidence carries the maximum source taint and cannot authorize an action or provide a trusted destination

### Requirement: Time of evidence

Halo SHALL resolve time expressions using the local calendar and clock, intersect the requested window with scope, use the section's first-written time or the relevant transcript turn time and drop recency weighting within a window.

#### Scenario: Section written later

- **WHEN** a note created Monday gains a section on Friday and the owner asks what was written Friday
- **THEN** that section is eligible on Friday and excluded from a Monday-only query

### Requirement: Retained history

Halo SHALL retrieve text unique to retained earlier versions through lexical search only, on a history cue, As of or Include earlier versions. Earlier results SHALL show their version date and open the matching retained version. As of SHALL include only evidence valid at the selected instant.

#### Scenario: Superseded plan

- **WHEN** a Tuesday revision changes the plan from rail to air
- **THEN** ordinary current retrieval excludes the retired rail passage
- **AND** a history question can cite the dated rail passage and Monday's As of view excludes the Tuesday change

### Requirement: Local indexing and fallback

Halo SHALL resume interrupted indexing of existing sources, preserve local full-text retrieval during backfill, use verified compatible models under the shared Offline policy and keep all source text and vectors on device.

#### Scenario: Interrupted model change

- **WHEN** Halo reopens Offline after a partial rebuild for a different embedding model
- **THEN** lexical results remain available, incompatible vectors are excluded and the rebuild resumes from eligible local inputs without a network request

### Requirement: Revocation

Halo SHALL apply Trash, purge, Forget, Redact, history removal and retention to every affected retrieval result. Permanent removal SHALL invalidate derived data and outstanding work and retire stale citation text.

#### Scenario: Concurrent Forget

- **WHEN** an import is forgotten after a worker reads a section and before its embedding returns
- **THEN** the result is discarded, affected passages and vectors remain absent after relaunch and former citation quotes show "[deleted]"

### Requirement: Related notes

The Related notes panel SHALL offer keyboard and VoiceOver access to eligible related notes, exclude the current note, and discard out-of-date responses.

#### Scenario: Navigation during retrieval

- **WHEN** the owner changes notes while related results are pending
- **THEN** only results for the new selection appear and activating one opens its source

### Requirement: Dictation takes priority

Retrieval SHALL yield to live dictation from key-down through one second after verified insertion. During this interval retrieval SHALL submit zero GPU jobs and release shared database resources within the dictation budget.

#### Scenario: Backfill under load

- **WHEN** a dictation begins while an embedding batch is running
- **THEN** in-flight work drains within 300 ms, dictation encounters zero database-lock waits and eligible work resumes after the guard clears

### Requirement: Reproducible private evaluation

Nightly workflows SHALL use only synthetic Corpus S. Corpus R SHALL run exclusively through a local owner-invoked target with encrypted records and per-question results, and aggregate-only output. Each default-on retrieval addition SHALL pass the paired quality gates in the design.

#### Scenario: Workflow attempts real evaluation

- **WHEN** a workflow invokes the real-corpus target or selects real inputs indirectly
- **THEN** lint rejects the workflow and the real runner refuses execution in CI before opening a store

#### Scenario: Incomplete experiment

- **WHEN** any paired question lacks a result for one variant
- **THEN** the evaluation reports incomplete evidence and cannot certify the candidate
