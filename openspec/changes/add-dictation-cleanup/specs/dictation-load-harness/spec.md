# Spec Delta: dictation-load-harness

## Purpose

Defines `make g0`, the dictation non-interference gate (synthesis D21) that this change ships and every later change that adds background work runs before merge on the M4 Max.

## ADDED Requirements

### Requirement: Fixture feed through the real path
A Debug-only launch argument `-HaloG0 <plan>` SHALL drive dictations from 16 kHz mono WAV fixtures through the real dictation controller, speech service, cleanup and insertion engine into a text view in Halo's own Debug window, starting and stopping each dictation with in-process key events, and SHALL post no keyboard event to any other app. Release builds SHALL NOT contain it.

#### Scenario: One trial
- **WHEN** the feed plays a 3 s fixture
- **THEN** the controller transcribes, cleans and inserts it into the target window and the trial records the outcome and the end-of-speech-to-inserted milliseconds from the controller's settled signal

#### Scenario: Halo is not frontmost
- **WHEN** macOS refuses Halo's activation, or another window or app takes focus, so that at a trial's key press or key release Halo is not the frontmost app, the G0 Target window is not its key window, or its text view does not have focus
- **THEN** the feed does not press or release the key for that trial, prints `g0 failed: target not frontmost: <reason>` and exits with a failure, and no trial's words reach any app

### Requirement: Paired interleaved conditions
The runner SHALL run trials in interleaved pairs (idle then load, load then idle, alternating), at least 200 pairs per condition by default, with a pluggable load that can start, stop and report its background step durations. This change SHALL ship an idle condition and one CPU load.

#### Scenario: Order
- **WHEN** the runner runs 4 pairs with the CPU load
- **THEN** the trial order is idle, load, load, idle, idle, load, load, idle

### Requirement: Gate report
The report SHALL print the count, p50, p95 and p99 of end-of-speech-to-inserted milliseconds per condition, the ratio of load p50 to idle p50 and the p99 background step, and SHALL fail when there are fewer than 200 pairs per condition, the ratio exceeds 1.05, any condition's p95 exceeds 500 ms, or the p99 background step exceeds 150 ms.

#### Scenario: A slow load fails
- **WHEN** the idle p50 is 200 ms and the load p50 is 220 ms over 200 pairs
- **THEN** the report fails the gate on the p50 ratio

#### Scenario: Too few pairs
- **WHEN** a condition has 199 pairs and every other clause passes
- **THEN** the report fails the gate on the pair count
