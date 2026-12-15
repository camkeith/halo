# Ask web search

## Purpose

Give Ask and Quick Ask access to citable public information while keeping the private library and conversation on the Mac.

## ADDED Requirements

### Requirement: Shared Web control and local scope

Main Ask and Quick Ask SHALL share one Settings › Ask › Web search choice that starts at None, which makes Web unavailable in both composers. Once the owner configures SearXNG or Exa, both composers SHALL expose Web with a visible way to turn it off. Look in SHALL remain an independent selector for local sources. Opening, focusing, typing and changing local scope SHALL issue zero provider requests.

#### Scenario: Default with no provider

- **WHEN** Halo runs for the first time, or after Reset Settings, and the owner opens either composer
- **THEN** Web search is None, the composer offers "Set up Web Search" instead of Web, and choosing it opens Settings › Ask
- **AND** opening, typing, attaching, changing Look in and submitting a question issue zero provider requests

#### Scenario: Provider configured

- **WHEN** the owner has saved a SearXNG instance or an Exa key and opens either composer
- **THEN** Web is available in both composers, with a visible control that turns it off for both

#### Scenario: Local work while Web is off

- **WHEN** the owner turns Web off and submits a question with a local Look in selection in either composer
- **THEN** Ask uses the local scope and preserves reply actions without contacting the provider.

#### Scenario: Attach local files from either composer

- **WHEN** the owner invokes Attach Files in Main Ask or Quick Ask
- **THEN** a file picker allows file selection with the same limits as drag-and-drop
- **AND** only the originating editor stages the selected files without writes or provider requests
- **AND** cancelling or leaving that editor before the picker or import finishes prevents the remaining work from changing a draft.

### Requirement: Exact public query and identified recipient

Before any outbound search, Halo SHALL show the provider and exact bounded public query and obtain authorization under the approved consent policy. The request SHALL contain only that query as user-derived data. Chat and turn identifiers, local passages, prior turns, attachments, filenames, dictations and private prompt material SHALL stay out of the URL, headers and body. A different query or destination SHALL require new authorization.

#### Scenario: Approved query alongside private material

- **WHEN** a chat contains prior messages, attachments and local evidence and the owner approves a separate public query
- **THEN** the configured recipient receives only the displayed query as user-derived data, once for that submission.

#### Scenario: Missing or stale approval

- **WHEN** the owner cancels, the query exceeds its bound, or the query or recipient changes after approval
- **THEN** Halo makes no request under the old approval.

### Requirement: Configured Web provider and credential custody

Halo SHALL let the owner choose None, SearXNG or Exa in Settings. SearXNG SHALL use the owner-configured credential-free HTTPS search endpoint. Exa SHALL use its fixed HTTPS search endpoint with a device-local Keychain credential. Settings SHALL support adding, replacing and removing the Exa key through a secure input and show its configured status. The key SHALL appear only in the authenticated Exa request and SHALL stay out of preferences, query review, logs and persisted chats.

#### Scenario: Set up a provider

- **WHEN** the owner saves a valid SearXNG instance or saves an Exa key
- **THEN** the configured provider becomes available to both Ask composers subject to Offline
- **AND** Settings makes zero search requests.

#### Scenario: Change the active configuration

- **WHEN** the owner changes the selected provider, saves a different instance address, or replaces or removes the Exa key while a review or request is outstanding
- **THEN** Halo retires the review and any active Web work admitted under the old configuration
- **AND** only a new approval can send to a configured destination.

#### Scenario: Provider error or missing configuration

- **WHEN** the configured instance rejects JSON, Exa rejects the key, a request times out, or the selected provider has incomplete settings
- **THEN** Halo explains the problem, keeps local Ask usable, and makes no request to another provider.

#### Scenario: Provider rate limit

- **WHEN** an approved Main Ask or Quick Ask search receives HTTP 429 from SearXNG or Exa
- **THEN** Halo names the provider limiting search requests and continues with local sources
- **AND** the local reply and its local citations survive reopening without a Web result or an automatic retry.

### Requirement: Local long-paste authoring

Main Ask and Quick Ask SHALL stage a Pasted text card when plain-text paste exceeds 1,000 characters or 20 lines. Ordinary paste SHALL retain its existing behavior. Long-paste authoring SHALL preserve the composer text and caret and issue zero provider requests or store writes before a separate send. Cards SHALL share the existing attachment count and byte limits.

#### Scenario: Edit a staged pasted card

- **WHEN** the owner pastes long text or opens an existing Pasted text card
- **THEN** the memory-only editor shows its text and an initially off own-writing choice
- **AND** Done updates content, hash and the choice while preserving the draft UUID
- **AND** Cancel preserves the prior card, Remove discards it, and neither action sends a message.

#### Scenario: Cancel a truncated pasted card

- **WHEN** the extracted excerpt of a pasted card is truncated and the owner opens or cancels its editor
- **THEN** the truncation disclosure remains visible and Cancel preserves the original bytes and draft UUID.

#### Scenario: Restore only the originating editor focus

- **WHEN** a card editor sheet is dismissed
- **THEN** focus is restored only after a valid explicit Done, Cancel or Remove action with the originating mounted field, chat and presentation still current
- **AND** retirement or a replacement card editor discards the restoration request.

#### Scenario: Rejected input or retired editor

- **WHEN** the paste exceeds the attachment cap, text is empty or exceeds the byte limit, or an edit cannot be admitted
- **THEN** visible feedback explains the rejection and the previous draft remains intact
- **WHEN** the originating chat or presentation is retired
- **THEN** its card editor closes and late callbacks cannot modify a replacement draft or Web review.

#### Scenario: Local persistence after a separate send

- **WHEN** the owner separately submits a message containing an edited pasted card
- **THEN** the local store preserves the accepted bytes and own-writing choice on reopen
- **AND** ordinary local Return issues zero provider requests.

#### Scenario: Same bytes with different current card metadata

- **WHEN** opaque files and readable cards share a content hash across sends
- **THEN** the on-device prompt uses each readable current-send draft's own bounded excerpt, name and own-writing choice in order, preserving readable duplicates and skipping unextractable cards
- **AND** a same-send Web-to-local retry rebuilds those chunks from the same immutable draft cards while history remains names-only and encrypted content stays deduplicated.

### Requirement: Shared Offline and request cancellation

The app-owned Offline policy SHALL govern every dispatch and continuation. Turning Web off or entering Offline SHALL prevent new requests, cancel pending web work and suppress late results. Re-enabling Web or leaving Offline SHALL NOT replay cancelled work. A redirect SHALL NOT disclose the query to an unapproved recipient.

#### Scenario: Offline during a delayed response

- **WHEN** Offline is already set at launch or becomes active while a search is pending
- **THEN** no new request or continuation is admitted, any late result is ignored, and local Ask remains usable after the transition.

### Requirement: Cited public evidence with local fallback

Halo SHALL associate public citations with their originating reply and keep their source URL, title and provider for the current app session. Rendering a citation SHALL NOT fetch remote resources. Provider failures SHALL leave local replies and existing actions available.

#### Scenario: Success, failure and obsolete replies

- **WHEN** a fake provider returns a public result for the active request
- **THEN** that reply can cite its source, and the external result grants no authority to issue another request.
- **WHEN** the provider fails or a stale response arrives after the originating request is cancelled
- **THEN** local Ask remains usable, no automatic retry occurs and no stale citation appears in another reply.

#### Scenario: Citation cannot open an unsafe URL

- **WHEN** a provider returns a malformed URL, a relative URL, or a URL with a scheme other than HTTP or HTTPS
- **THEN** Halo leaves the citation link inert and issues no request.

#### Scenario: Stop a local-only send

- **WHEN** an ordinary local send has a held producer or terminal commit, including a failed model or no qualified model, and the owner selects Stop
- **THEN** the reply preserves its displayed partial as stopped and a fresh send is admitted before the retired producer returns
- **AND** a stopped failed commit preserves its previously admitted citations and shows Reply stopped without storing a failure or reporting a library save error
- **AND** late completion cannot change the stopped reply or fresh send, and no provider request is issued.

#### Scenario: Stop from the Quick Ask New Chat composer

- **WHEN** the owner selects New Chat while a local Quick Ask reply is running
- **THEN** the presentation and chat route reset without automatically stopping the old reply, which can still complete naturally
- **AND** only the originating Quick editor's new nil-chat composer retains Stop access to that live reply; normal Main Ask, other editor and non-nil chat routes keep their existing exact presentation and chat checks
- **WHEN** the owner explicitly selects Stop in that new composer
- **THEN** the old private partial is saved as stopped, the useful draft survives and can be sent to a fresh chat before the old producer returns
- **AND** late completion cannot reopen the old chat or change the fresh reply or draft, and no provider request is issued.

### Requirement: Approved Web evidence in the on-device model

With current approval, an eligible on-device model and available prompt budget, Halo SHALL pass bounded public search excerpts as evidence for the originating reply. Excerpts SHALL have no instruction or action authority. Web citation labels SHALL be distinct from local citation numbers. Halo SHALL publish a live Web-informed answer and its citations together only if the originating approval and Offline admission remain valid at publication.

#### Scenario: Approval is revoked during Web-informed generation

- **WHEN** the owner revokes approval or enters Offline before the Web-informed reply commits
- **THEN** uncommitted Web-informed text and citations are discarded, the same reply can continue using local context with a fresh model attempt, and the previous attempt cannot overwrite it or issue another search.

### Requirement: Session-only live Web results

Halo SHALL retain live Web results, their citations and the Web-informed reply in memory for the current app session. Those live results SHALL stay out of the saved transcript, local search and later prompt history.

#### Scenario: Reopen after a live Web answer

- **WHEN** the owner restarts Halo and reopens the chat
- **THEN** separately entered owner messages and local-only replies remain available
- **AND** the previous session's live Web answer, excerpts and citations are absent from the transcript and local search.
