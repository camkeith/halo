# Context retrieval

## Purpose

Find local evidence by wording, meaning and time while preserving the owner's scope, source history and deletion choices.

## ADDED Requirements

### Requirement: Scoped evidence

Ask, Quick Ask and the agent's read-only library search SHALL combine lexical and semantic matches for eligible current evidence, preserve source provenance, restrict both searches to the selected scope and return a bounded number of dated passages. Each passage SHALL identify its speaker or note path when available and carry a citation ID bound to the returned source, version and span.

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

### Requirement: Search by the agent

The agent's library search SHALL use the same retrieval as Ask, read a time from its words, number each source for one reply and refuse a kind outside the question's scope. Arguments of its own for a start, an end, a limit and a page are not required.

#### Scenario: Kind outside the scope

- **WHEN** Look In holds only notes and the agent searches meetings
- **THEN** the search is refused and returns no passage

### Requirement: Time of evidence

Halo SHALL resolve time expressions using the local calendar and clock, intersect the requested window with scope, use the section's first-written time or the relevant transcript turn time and drop recency weighting within a window.

#### Scenario: Real range

- **WHEN** the owner asks on Friday what was said about the budget since Monday
- **THEN** only evidence from Monday until Friday is eligible, and the evidence line names those days
- **AND** when none of it matches, Halo looks at other dates and says so

#### Scenario: Event on the named day

- **WHEN** the owner asks what was said about the gutter before lunch yesterday, and older evidence also names the gutter
- **THEN** yesterday's evidence is eligible

#### Scenario: Day still to come

- **WHEN** the owner asks on Monday which work is due by Friday
- **THEN** every date is eligible, and evidence from today is not left out
- **AND** the same holds for work due on Friday, for a trip from Wednesday to Friday, for an appointment on Thursday or Friday, for a time from Friday on and for a time after this week

#### Scenario: Named day on a busy topic

- **WHEN** the owner asks what changed in the launch plan this week, and more evidence from earlier weeks matches than an answer has places
- **THEN** every date is eligible, and the best evidence from this week keeps up to half of the places
- **AND** the same holds for a question that may mean the next Friday, such as whether there is anything about the launch on Friday

#### Scenario: Busy time

- **WHEN** a question asks for a whole time that holds 1,140 items and 12 passages fit
- **THEN** the evidence line says that these are the newest 12 of 1,140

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

#### Scenario: Film without input

- **WHEN** another app keeps the display on and nobody has touched the Mac for a minute
- **THEN** indexing waits, and no app's name is read or logged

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

Nightly workflows SHALL use only synthetic Corpus S. Corpus R SHALL run exclusively through a local owner-invoked target with encrypted records and per-question results, and aggregate-only output. A stored question SHALL hold no words copied from a source and SHALL be erased with any item it asks about.

#### Scenario: Workflow attempts real evaluation

- **WHEN** a workflow invokes the real-corpus target or selects real inputs indirectly
- **THEN** lint rejects the workflow and the real runner refuses execution in CI before opening a store

#### Scenario: Evidence erased

- **WHEN** the owner deletes, redacts or forgets an item that a stored question asks about
- **THEN** the question and its results are gone from every table and page

#### Scenario: Incomplete experiment

- **WHEN** any paired question lacks a result for one variant
- **THEN** the evaluation reports incomplete evidence and cannot certify the candidate

### Requirement: Rules are scored before they are on

Before a release, each default-on retrieval addition SHALL pass the paired quality gates in the design, or the release notes SHALL name the gate that has not run. A new rule that changes what a model answers from SHALL stay off until it has been scored.

#### Scenario: Unscored rule

- **WHEN** a rule that writes whole dates into the prompt ships before its answers were scored
- **THEN** Ask's prompt is the same as before, and the evaluation can turn the rule on by name
