# Spec Delta: model-catalog

## Purpose

Defines Halo's bundled list of tested language models, how it is built by Halo's own Swift gate, how Halo ranks it for this Mac, and how catalog models are downloaded.

## ADDED Requirements

### Requirement: Bundled catalog from the Swift gate only
Halo SHALL ship `ModelCatalog.json` inside the signed app bundle with a header (schema, sequence, generation date, engine, prompt and gate versions, selection rule) and entries that each carry a complete pin (40-hex commit, per-file size and SHA-256), license, model type, memory geometry and lab results. Every lab result SHALL come from Halo's Swift gate on the linked engine, from an optimized build when it carries a speed. Showing the catalog SHALL make no network request.

#### Scenario: Catalog lint
- **WHEN** `make lint` runs with a catalog row whose harness is not the Swift gate, whose engine differs from the linked engine, whose spec lacks a SHA-256, or whose speed came from a build without Swift `-O`
- **THEN** the lint fails and names the row

#### Scenario: Tier defaults agree with the registry
- **WHEN** the catalog resource test compares the bundled catalog's entries with the compiled registry
- **THEN** each tier default's spec in the catalog equals its registry spec

#### Scenario: Reference tasks stay out of the device fixtures
- **WHEN** a reference-set task id also appears in the device fixtures
- **THEN** the lint fails

### Requirement: Headless gate runner
Only a Debug build of the language model service SHALL run, from launch arguments and without the app, the quick check stages and the job probes for Ask (11 device tasks, a disjoint reference set, mock tools, strict schema validation) and meeting notes (a device and a disjoint reference meeting with planted action items and decoys), with the production loader and generator and fixtures from a path given on the command line, and SHALL write the catalog.

#### Scenario: Probe bars
- **WHEN** the runner scores the Ask device probe for a model that completes 6 of 11 tasks
- **THEN** that model's Ask result is recorded as not passed

### Requirement: Maintainer catalog run
`make catalog` SHALL build Debug with optimization, run the gate runner for every installed tier default and lint the result. CI SHALL NOT run it.

#### Scenario: Catalog run
- **WHEN** `make catalog` runs on a Mac with the 4B tier default installed
- **THEN** `App/Resources/ModelCatalog.json` holds a 4B entry with Ask and notes lab results, the run date and the chip, and the lint passes

### Requirement: Eligibility and order for the Main model job
Halo SHALL rank catalog entries for the Main model job with one pure rule. Eligible entries run on the linked engine, fit the LLM budget at the notes context (none below 16 GiB, where there is no budget), and are qualified for Ask and notes (a lab pass on this engine plus a passed or pending local quick check). Clean passes order first, then notes reference score, Ask reference score and smaller memory. Entries whose 90% Wilson intervals overlap the top entry are marked as not distinguishable.

#### Scenario: Tie marking
- **WHEN** two eligible entries score 18 of 19 and 17 of 19 on the Ask reference set with equal notes scores
- **THEN** the second is marked "Can't tell apart on Halo's tests"

### Requirement: The tier default leads a tie
When this Mac's tier default (synthesis D10) is not distinguishable from the top entry and has the same clean or limited standing, the ranking SHALL order the tier default first. A tier default with intervals apart from the top entry's SHALL keep its place.

#### Scenario: The tier default leads a tie
- **WHEN** on a 48 GB Mac the 9B scores 6 of 6 and the 35B-A3B 5 of 6 on the notes reference set, both 19 of 19 on the Ask reference set, both clean passes
- **THEN** the 35B-A3B orders first and the 9B is marked "Can't tell apart on Halo's tests"

### Requirement: Best for this Mac
Best SHALL be the first eligible entry meeting this chip's speed target (notes ready within 10 s of stop on Max-class chips and 60 s elsewhere, Ask turn under 6 s), otherwise the fastest clean pass labelled slower than Halo's target. The rule SHALL name the synthesis D10 tier default on 16, 32, 48 and 64 GB Macs for the tier defaults' fixture catalog, and on 48 GB for the committed catalog.

#### Scenario: D10 reproduced
- **WHEN** the ranking runs on a fixture catalog of the three tier defaults for a 48 GB M4 Max
- **THEN** Best is Qwen3.6-35B-A3B and the alternatives are the 9B and the 4B

#### Scenario: Nothing meets the speed target
- **WHEN** no eligible entry meets the speed target on a base-chip fixture
- **THEN** Best is the fastest clean pass and the line says it is slower than Halo's target

### Requirement: Catalog downloads on request
Every catalog and tier-default model SHALL download only when the owner presses its Download button, labelled as leaving this Mac for huggingface.co and its download network, through the existing verified store, one download at a time, with Pause, Resume and Cancel.

#### Scenario: Pause keeps bytes
- **WHEN** the owner pauses a download at 1.3 of 3.1 GB and later resumes it
- **THEN** the verified staged bytes are kept and only the remaining files are requested

### Requirement: Paused after relaunch
Queued and paused downloads SHALL persist across relaunches and SHALL stay paused after a relaunch until the owner presses Resume.

#### Scenario: Relaunch with a queued download
- **WHEN** Halo quits with one download running and one queued, and is opened again
- **THEN** both rows read paused with their kept bytes, and no request is sent until Resume is pressed
