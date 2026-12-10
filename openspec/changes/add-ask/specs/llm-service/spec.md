# Spec Delta: llm-service

## Purpose

Adds the minimal seam Ask needs in `HaloLLM.xpc`: streaming events delivered to a client-exported sink, and fair sharing between interactive jobs with a memory reservation ledger. Prompt-prefix reuse is a recorded follow-up.

## ADDED Requirements

### Requirement: Streaming generation
The service SHALL offer a streaming generation call that, while it runs, sends one-way events to a sink the client exports on its connection: phase changes (loading with a fraction, waiting for memory, paused for dictation, waiting for its turn, prefill, writing) and text that has become stable since the last event, coalesced to at most one event per 50 ms. The call's reply SHALL still be the full `LLMResult`. Text events SHALL never end inside a UTF-8 sequence, and no text SHALL be logged.

#### Scenario: Streamed text equals the result
- **WHEN** a streaming request finishes with `stop` or `length`
- **THEN** the client delivers any missing suffix before returning, or emits one client-local replacement of the preview if the final decode rewrites earlier text, so the accumulated preview equals the result's text

#### Scenario: Interrupted stream
- **WHEN** the service exits during a streaming request
- **THEN** the client ends the call as `cancelled` and delivers no further events for it

#### Scenario: Events reach the client
- **WHEN** a streaming request runs through the production service listener
- **THEN** at least one event reaches the client's sink before the reply

### Requirement: Service callbacks are one-way and opt-in
A service SHALL send a client only one-way event messages, to a sink the client exported on its own connection for a call it made. The callback interface SHALL be set on a service connection only when that service passes it to the service host, and on a client connection only when that client passes a sink; both SHALL be set before the connection activates. `HaloSpeech.xpc` and the ping path SHALL pass none and behave as before.

#### Scenario: Speech unchanged
- **WHEN** the speech service accepts a connection
- **THEN** the connection has no remote object interface, as before this change

### Requirement: Fair share between interactive jobs
An interactive job SHALL yield the scheduler at a step boundary when another interactive job waits and it has run one prefill step or 16 decode steps since it last acquired, so interactive jobs interleave with their own caches. Background jobs SHALL still yield to every interactive job, and the dictation guard SHALL still stop every job at its next step.

#### Scenario: Two streams
- **WHEN** two interactive requests decode 200 tokens each at the same time
- **THEN** their generated token counts stay within 20 percent of each other until one finishes

#### Scenario: Long prefill
- **WHEN** one interactive request prefills 4,096 tokens while another is decoding
- **THEN** the decoding request waits at most one prefill step between its tokens

### Requirement: Memory reservations for interactive jobs
Each admitted generation SHALL reserve its peak memory until it ends, admission SHALL subtract the part of other reservations not yet allocated, and an interactive job that waits for memory while another interactive job is generating SHALL wait without holding the scheduler.

#### Scenario: Second stream waits for memory
- **WHEN** one interactive request is decoding and a second does not fit in free memory minus the first one's remaining reservation
- **THEN** the second shows waiting for memory while the first keeps producing tokens

#### Scenario: No overcommit
- **WHEN** several interactive requests are admitted
- **THEN** the sum of their reservations never exceeds free memory minus the margin at admission
