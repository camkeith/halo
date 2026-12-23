# Spec Delta: knowledge-graph

## ADDED Requirements

### Requirement: One encrypted temporal graph with citable evidence

Halo SHALL extend the encrypted Notes graph with entities, aliases, addresses, mentions, co-occurrences, `activity_day`, distinct pairs and suppressions. The app-only writer SHALL use `graph_node`, `edge` and `edge_evidence`, with typed predicates, exact evidence and maximum input taint. Validity and record/expiry clocks SHALL be separate, preserving original zone and date phrase. Dates SHALL be attributes, not nodes.

#### Scenario: An edge writer attempts to use the reserved layer
- **WHEN** an app caller proposes a layer D edge before 19b
- **THEN** this change's graph API rejects the write and leaves the shared table unchanged; its writers accept only A, B, C and E

#### Scenario: An old note was changed after the anchor date
- **WHEN** an assertion is present in March, is removed in April, and is restored in June
- **THEN** During and As of use actual observation intervals and retained memberships, not June's revision in April, and the March citation opens the exact retained version, block or section and half-open UTF-16 span or reports unavailable

#### Scenario: A note title collides with an entity or Vault target
- **WHEN** Notes adopts an authored ghost or a known attachment while independent B, C and E evidence refers to a similarly named entity
- **THEN** only eligible authored note links are resolved by that Notes path; derived identities and Vault's explicitly bound or unresolved per-occurrence targets do not silently change

### Requirement: Deterministic resolution separates links from authority

The resolver SHALL use exact evidence-backed IDs, unique compatible names, confirmed aliases or confirmed addresses. It SHALL preserve ties and distinct pairs. `NLTagger` SHALL propose spans, not identities. Fuzzy matches SHALL remain unconfirmed. Merges/splits SHALL be explicit and undoable.

#### Scenario: Resolve a first name without a full-name match
- **WHEN** a mention supplies only a first name
- **THEN** it links to one compatible in-episode attendee; with zero compatible attendees it may link to one eligible Contacts candidate only under the deterministic rule approved and frozen in O2

#### Scenario: A name is spelled two ways and the meeting has two similar people
- **WHEN** a finalized segment refers to a plausible ASR variant, two compatible matches exist, and the owner has previously marked them distinct
- **THEN** neither identity is selected or merged; a salient review can show the original span and candidates, and reindexing honors the distinct pair

#### Scenario: A Contacts candidate cannot break an attendee tie
- **WHEN** two in-episode attendees match the same first name and one Contacts-seeded Person otherwise meets the approved fallback rule
- **THEN** the mention stays unresolved and the Contacts fallback does not run

#### Scenario: A lookalike address appears in an invitation or imported note
- **WHEN** an unconfirmed attendee/import address helps disambiguate a compatible occurrence, or conflicts with another identity's address
- **THEN** it keeps its original source, taint and lack of confirmation even after name or alias confirmation, and the conflict can appear in Inbox; it is not a grounded recipient and does not appear in ordinary graph read results, export, logs or notifications

### Requirement: Calendar history and Contacts require separate opt-in

Build your brain SHALL offer skippable, independent Calendar history and Contacts options; People SHALL also offer Contacts. Both read-only adapters SHALL require system permission, source consent and the shared Vault recovery gate, obey approved field and record scopes, and offer Forget. Calendar data SHALL be mixed and Contacts data third-party.

#### Scenario: Existing Calendar permission but no graph grant
- **WHEN** the owner opens Home after granting Calendar access to Meetings and skips both offers
- **THEN** no graph provider reads, prompts or jobs occur, and Notes and other eligible graph sources remain available

#### Scenario: Source opt-in is blocked by recovery verification
- **WHEN** the owner requests Calendar or Contacts backfill and the shared recovery gate is unsatisfied
- **THEN** the offer shows recovery is required, no provider read, graph source write or job occurs, and existing reads and Forget remain available

#### Scenario: Recurring events and a recording
- **WHEN** two eligible occurrences of one scoped recurring series fall in the last 12 months and a recorded meeting carries the exact key of one occurrence
- **THEN** one Event node holds distinct occurrence evidence, one logical `ATTENDED` relation per Person/series uses only that person's eligible occurrence intervals and states that it rests on an invitation, and the recording links with `OCCURRENCE_OF` to the same Event
- **AND** the gap between occurrences is not attendance, replay or a moved occurrence does not duplicate a proven identity, same-name events in another calendar do not merge, and an ambiguous link remains unresolved, two recordings of one occurrence included

#### Scenario: An invitation is not presence
- **WHEN** any reader returns an `ATTENDED` relation whose evidence is a calendar occurrence
- **THEN** the relation reports the basis `invited`, never `present`, and it is returned only to a reader that asked for calendar relations while the refresh it came from is the active one

#### Scenario: A calendar is refreshed
- **WHEN** the owner refreshes a calendar in which an occurrence moved and another is gone
- **THEN** the moved occurrence keeps its identity and evidence row with its new time, only the missing occurrence's evidence is removed, and the positions the owner pinned for people and meetings stay
- **AND** they stay with their Undo when the last invitation goes, whether by a refresh, a changed guest list, a withdrawn calendar or Forget
- **AND** the titles, guests and days that the refresh replaced are erased with the replaced refresh itself, without waiting for power or an idle Mac, and after a restart if the library closed first

#### Scenario: Partial access and Forget
- **WHEN** Contacts yields a limited grant or permission is lost mid-backfill, and the owner Forgets the source
- **THEN** no provider read outside the permitted set occurs, queued work cannot republish removed data, source-only names, aliases and any approved Contacts-derived `MEMBER_OF` evidence are removed, and independent owner entities and original Contacts/Calendar records are untouched

#### Scenario: Extra data is available from an authorized source
- **WHEN** a provider has event notes, other invitees' responses, or Contacts fields outside the O1-approved projection
- **THEN** Halo does not request or ingest those fields; any separately approved Contacts email has isolated provenance and does not widen graph output

#### Scenario: Contacts scope has not been widened
- **WHEN** Contacts is enabled with the names-only scope
- **THEN** Halo requests only names and does not emit Contacts-derived `MEMBER_OF` unless O1 explicitly approves the minimum organization field and its use

### Requirement: Graph seeding reuses committed source writers

Halo SHALL resumably seed entities and layer B from eligible committed notes and finalized meetings and reconcile C only through committed producer projections with intact review status. Backfill SHALL NOT infer facts from prose, rerun a summarizer or index unapproved sources. Matches and co-occurrences SHALL retain exact evidence. Activity days SHALL count surviving distinct evidence. Unlinked mentions and editor `@` completion SHALL reuse the alias index.

#### Scenario: Replay and revision changes during backfill
- **WHEN** backfill is interrupted, a committed note changes behind its cursor, and another source has a generated unreviewed action
- **THEN** dirty-source reprocessing uses the current eligible version once, variant duplicate jobs do not create additional edges, and the unreviewed action is not accepted or summarized again

#### Scenario: Many people are named together
- **WHEN** one note version or meeting names 25 known people and companies, some of them more than once
- **THEN** the 20 named most often are paired once each, a tie goes by identifier, an unresolved name pairs nobody, and publishing the same text again adds no pair

#### Scenario: Activity days are counted again
- **WHEN** a person's evidence changes and their days are rebuilt
- **THEN** each day holds the number of distinct surviving notes, meetings and occurrences, a second version of a note on one day counts once, and a position the owner pinned does not move

#### Scenario: Link a real mention from the inspector
- **WHEN** an alias appears in body text, a code span, and an already linked passage
- **THEN** only the eligible unlinked text is shown, Link and Link All recheck the exact version and are journaled, and evidence in a read-only transcript can be opened but is never rewritten

### Requirement: Effective state and journaled relationship edits

Halo SHALL journal layer E edits with stable identities, dependencies, `author` and optional `turnID`, without exposing agent dispatch. Accepted single-valued state SHALL not overlap per subject, predicate and scope. A replacement SHALL name the assertion it closes. Replace and End SHALL preserve history. Tainted input SHALL NOT auto-close an owner edge; propose a bound review action instead. Undo/Redo SHALL respect later edits and removal of evidence.

#### Scenario: A voice label binds to an existing Person
- **WHEN** the authorized row 16c consumer resolves a confirmed Person and explicitly binds a label to that Person under the expected revisions
- **THEN** the identity binding is journaled and undoable while its evidence survives, without creating a voice profile, storing a centroid or bypassing row 16c consent
- **AND** Forget invalidates dependent bindings and stale Undo cannot restore them; ambiguous or unconfirmed Person lookup cannot be bound

#### Scenario: A source tries to replace the current owner
- **WHEN** a tainted meeting suggests changing a single-valued responsibility already set by the owner
- **THEN** the owner edge remains effective and a bound supersede card shows the proposed change; explicit approval creates the journaled replacement without clearing provenance or rewriting the old validity interval retroactively

#### Scenario: Replace one workplace with another
- **WHEN** the owner replaces a workplace with another company from a stated date, for a time or for good
- **THEN** one undoable edit closes the old assertion on that date, opens the new one, and lets the old one continue after a replacement that ends first
- **AND** a second job held at the same time stays, since a workplace is single-valued per person and company
- **AND** a date outside the old assertion, or a replacement that would run over a state stated for a later time, is refused, and erasing one of the two companies keeps the other's assertion

#### Scenario: Undo a merge after a later edit
- **WHEN** the owner merges two Persons, edits one surviving alias and then undoes the merge
- **THEN** Undo restores only eligible fields it can safely invert, reports protected later edits, and rebuilds counts/mentions from surviving evidence instead of restoring stale rows

### Requirement: People, Companies and Inbox are usable before the Graph canvas

Halo SHALL ship People with a Companies toggle, pushed Person/Organization pages with citable dated state timelines, and an accessible Inbox with address conflicts, alias collisions, salient identity issues, supersession decisions and review rules. The queue SHALL deduplicate and batch daily and SHALL offer scoped Always for this alias, Keep Separate and Ignore with Undo. The shipped section registry SHALL determine digits; no Graph or Ask placeholders.

#### Scenario: The same ambiguity appears on every reindex
- **WHEN** revisions of an eligible meeting contain repeated instances of the same unresolved surface
- **THEN** review presents one deduplicated issue in the daily batch rather than per-span alerts, and confirmation rechecks the latest eligible evidence under the journal transaction

#### Scenario: A standing answer meets someone new
- **WHEN** the owner chose Always or Ignore for a shared name and another person with that name is added, or two of its people are kept separate
- **THEN** Always no longer answers and the name is asked about again, and Ignore holds only while the same records share the name

#### Scenario: Merge two records that were kept separate
- **WHEN** a merge, or the Redo of one, would join two records that the owner kept separate, directly or through a third record
- **THEN** nothing is merged until the owner takes Keep Separate back

#### Scenario: Resolve a stale Inbox card by keyboard
- **WHEN** a keyboard or VoiceOver user acts on a conflict whose source changed after the card was displayed
- **THEN** Halo does not apply the old action and announces that refresh is needed; navigation preserves accessible focus and the valid new conflict can be reviewed

### Requirement: Scoped state cards and explicit graph tools preserve hybrid retrieval

Halo SHALL expose bounded app-local `get_entity`, `graph_neighbors`, `timeline` and renderer snapshot reads with scope, time and eligible evidence. B SHALL NOT affect passage ranking or accepted state. Explicit PPR SHALL use only eligible accepted A/C/E, excluding hubs. State cards SHALL use accepted single-valued evidence, at most six lines within the shared budget. D14 non-inferiority SHALL gate automatic state cards; no PPR, D or entity expansion in default hybrid.

#### Scenario: A bounded graph traversal sees tempting but disallowed edges
- **WHEN** an explicit PPR request has accepted, suggested, stale and co-occurrence edges plus hubs in the candidate neighborhood
- **THEN** only eligible accepted A/C/E edges participate, excluded paths cannot affect rank, no more than 150 results at depth three are returned, and truncation/stale cursor outcomes are explicit

#### Scenario: A current-state question refers to an ambiguous person
- **WHEN** the name or relative event date is unresolved or the only available evidence is suggested
- **THEN** no accepted state or expanded time range is fabricated, and baseline hybrid ranking remains unchanged

### Requirement: Source deletion outranks graph history and output

Halo SHALL register graph invalidation before startup sweeps. Purge, Forget, Redact, removal from history, retention and thinning SHALL remove unsupported graph derivatives and Undo payloads in the source transaction, regardless of pins, fencing all queued and cached output. Trash SHALL hide until eligible Restore; lock SHALL discard graph RAM. Successful WAL truncate SHALL precede erasure completion.

#### Scenario: Forget races with open pages, queued reindex and export
- **WHEN** imported notes or an ingested source are Forgotten while a Person page is open and old graph work and a Vault export are pending
- **THEN** late rows/cursors, taps, publication and Undo cannot retrieve removed data, related counts are reconciled to independent live sources, and the stale export fails its existing generation check
- **AND** original files and previously exported plaintext copies are not claimed erased

#### Scenario: Ordinary audio expiry
- **WHEN** a meeting loses audio but retains eligible final text
- **THEN** supported edges and their text citations remain; playback is unavailable

### Requirement: Vault exports only eligible graph data

Explicit Obsidian export SHALL project eligible current layer E links with validity using the Vault ID/path map and approved namespaced representation. Export Everything SHALL include approved portable owner-authored graph records. Neither SHALL export source-only Contacts/Calendar fields, address metadata, derived caches or review suggestions, create fake target files, or bypass the destination and purge fence.

#### Scenario: Graph export is not approved yet
- **WHEN** the owner exports before O3 approves graph data in exports, as in 0.0.2
- **THEN** no export contains a person, company, relation, address or graph identifier

#### Scenario: Re-export a relation after its target is purged
- **WHEN** an eligible note-to-note relation was previously exported and the target is now purged
- **THEN** a successful managed re-export omits the retired relation, reports any unmapped links, and uses Vault's ownership checks so no unrelated destination bytes are touched

### Requirement: Quality and dictation gates measure shipping paths

Automatic layer C acceptance SHALL require G4 (at least 0.90 precision on 100 audited accepted outputs per exact tier/path). Unqualified and 16 GB generated output SHALL stay suggested until reviewed. G5 SHALL require duplicates <5%, over-merge <1% and at most three deduplicated review cards per meeting hour including overflow, with minimum coverage. Automation SHALL use synthetic data only. Graph work SHALL yield to the shared guard off the hotkey path and pass G0 before merge.

#### Scenario: Invalid or incomplete gate evidence
- **WHEN** the scorer sees a tier with insufficient sampled output, a resolver that attains low apparent error by omitting labelled identities, or a stale benchmark receipt
- **THEN** it cannot record a pass; automatic acceptance remains off for that tier/path and failed G5 blocks acceptance of the resolver

#### Scenario: Dictation during graph work
- **WHEN** the optimized M4 Max candidate runs real graph and retrieval work in `brain-saturated` under the shared 3 s/6.5 s paired G0 fixtures
- **THEN** each qualifying arm has at least 200 matched ABBA pairs, audio-end-to-insertion passes the paired one-sided 95% p50 ratio upper bound of 1.05 and absolute latency budgets, cleanup p95 ≤250 ms, applicable GPU step p99 ≤150 ms, drain ≤300 ms, CPU work yields within 10 ms, and zero guard violations or dictation DB waits
- **AND** missing actual work, pairs or required observations fail; producer-available `meeting-prefill`, `ask-generating` and `postpass-summary` use existing canonical names, and pending arms or unsupported base-chip cells are not labelled release passes
