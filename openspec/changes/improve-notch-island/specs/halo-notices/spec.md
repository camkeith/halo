# Spec Delta: halo-notices

## Purpose

Defines Halo's own notifications: one catalog rendered by the notch and the floating bar, their tiers, roles and lifetimes, how they queue around dictation, where they stay afterwards, how they are announced, and the Settings rows that control them. Only Halo's notices are shown; nothing from other apps or agents.

## ADDED Requirements

### Requirement: One notice catalog for both surfaces
Every notice Halo shows SHALL come from one catalog, each notice with a coalescing key, a tier (P0 to P3), a role (info, warning, error), one trailing reading, a one-line title, an optional detail, at most one action, a life, a durable home and its announcement. The notch and the floating bar's notice card SHALL render the same notice with the same words. Notices SHALL come only from Halo and never show transcript text, a file path or clipboard contents.

#### Scenario: Same words on both surfaces
- **WHEN** a dictation ends with nothing heard, once on a notched Mac and once on an external display
- **THEN** both show "Halo heard nothing." with "Check the microphone." and a "Choose a microphone" action

### Requirement: Catalog contents
The catalog SHALL contain the P0 blockers B1, B2, B4 and B5; the P1 dictation outcomes D1 to D13, C1 and the one-time tip T1; the P2 notices H1 to H5, L1 and M3 to M5; and the P3 notices M2, M6 and the confirmation C2, with the words, roles, readings, actions, lives and homes that task 5.2 lists. A notice for a feature that is not built SHALL NOT exist.

#### Scenario: Couldn't type into an app
- **WHEN** a dictation ends with `copiedInstead(.appNotAllowed)` for Figma
- **THEN** the notice reads "Halo can't type into Figma." with "Copied. Allow it in System Settings.", a warning badge, the `doc.on.clipboard` reading and an "Open Privacy & Security" action

### Requirement: The floating bar's notice card
The floating bar's notice card SHALL show every notice's title and detail without truncation, on up to two lines each, with the action as an icon button that carries its verb in a caption, help tag and VoiceOver label.

#### Scenario: Long copy on the floating bar
- **WHEN** D5 for "Microsoft Word" or M4 shows on the floating bar's notice card
- **THEN** the title and detail are shown in full on at most two lines each, and the action is an icon button whose caption and help tag carry its verb

### Requirement: Retry in place
"Couldn't transcribe." (D10) SHALL offer Retry, which SHALL run the history retry pass without activating Halo, so the user stays in the app they were writing in. On success Halo SHALL update the last dictation with the new words and show "Transcribed." with "Paste into <app>"; on failure it SHALL show D10 again with "Open in Dictations" as its action.

#### Scenario: Retry from the notice
- **WHEN** D10 shows while Mail is frontmost and the user clicks Retry, and the retry succeeds
- **THEN** Mail stays frontmost and "Transcribed." appears with "Paste into Mail", which pastes the new words

### Requirement: The role badge
A notice's mark SHALL be the ink-3 still hourglass, never gold, carrying its role as a filled badge (`info.circle.fill`, `exclamationmark.triangle.fill` or `xmark.octagon.fill`) inside a 1.5 pt black knockout ring, so the role reads by shape without colour.

#### Scenario: Grayscale
- **WHEN** the three badges are rendered with a grayscale filter
- **THEN** each is distinguishable by its inner glyph and outline, and each edge sits on black

### Requirement: Only owed answers expand without intent
P0 notices SHALL appear expanded at once, even over an open dial. P1 notices SHALL appear expanded right after Writing, from the capture wings. P2 and P3 notices SHALL appear only at rest, as compact 40 pt wings, and SHALL expand only on a hover dwell, a click or the "Show Halo Controls" shortcut. After it closes, an unresolved P2 SHALL stay reachable as the status figure and as Aware's compact form.

#### Scenario: P2 never unfolds on its own
- **WHEN** H3 "Halo can't type into apps." is posted at rest and the pointer never reaches the notch
- **THEN** it shows compact for 6 s and retracts without expanding

### Requirement: One notice at a time, in order
Only one notice SHALL be visible at a time, in the order P0, P1, P2, P3; a newer notice of the same key SHALL replace the old one in place. A queued notice SHALL re-check its condition before showing and be dropped silently when it no longer holds. An open dial SHALL be replaced in place by a P0 or P1 and never by a P2 or P3, which wait as the status figure.

#### Scenario: Stale notice
- **WHEN** M3 is queued during a dictation and the download succeeds before rest
- **THEN** M3 is never shown

### Requirement: Dictation comes first
The dictation key SHALL retract a visible notice in the same frame, drop a P1 to the status item's notice line and the status figure, and re-queue a P2 or P3 whose condition still holds. During capture only a P0 from the hotkey path SHALL show. After a dictation its P1 SHALL show at once, and queued P2 and P3 notices SHALL wait for rest plus 1.5 s.

#### Scenario: Hotkey during a notice
- **WHEN** D1 is showing and the user presses the dictation key
- **THEN** D1 retracts on the same frame, its text stays in the status item's notice line for 120 s, and the capture wings appear

### Requirement: Lifetimes
Lives SHALL follow the action, not the role: P0 8 s or until the next dictation key; every P1 with an action 6 s; a P1 without an action 4 s; P2 6 s compact; P3 4 s; the confirmation C2 1.5 s compact. Hovering a notice SHALL pause its countdown, which resumes with at least 1 s left. "Keep notices on screen" SHALL scale lives: Standard, Longer (double), or Until I close them (no timer for P0 and P1, an expanded notice the user opened stays until closed, compact P2 and P3 keep their lives).

#### Scenario: An action gets time to reach it
- **WHEN** D12 "Halo heard nothing." with "Choose a microphone" shows
- **THEN** it stays 6 s, as every P1 with an action does

#### Scenario: Until I close them
- **WHEN** the setting is Until I close them and D1 shows
- **THEN** D1 stays until the user closes it or presses the dictation key

### Requirement: Rate limits and the return re-post
Halo SHALL show at most one P3 per 60 s, and the same P2 key at most once per launch or wake unless its state changes. A show during which the user was idle for its whole life SHALL NOT count, and Halo SHALL show that P2 again once on the first input after the idle stretch or on unlock.

#### Scenario: Notice missed while away
- **WHEN** H1 shows compact while the user has been idle longer than its life
- **THEN** it shows compact again on the user's first input, and only that show counts toward the limit

### Requirement: Suppression
Halo SHALL show no notice while the screen is locked or asleep (a P1 from before sleep is dropped, except D8, which shows once after unlock), and none while Hide While Presenting is on, P0 included. While Halo is hidden for 1 hour or until relaunch, only P0 SHALL show. With a full-screen app in front, only P0 and P1 SHALL show. A notice whose fact a visible Halo window already shows SHALL NOT be drawn. Notices SHALL make no sound and no haptic.

#### Scenario: Model ready while Settings › Models is open
- **WHEN** a model finishes downloading while the Models pane is visible
- **THEN** M2 is not drawn in the notch

### Requirement: Durable homes
Every notice SHALL keep a home after it closes: the status item's notice line for 120 s, Halo Needs Attention, Dictations, Settings › Models or Diagnostics, as the catalog assigns. The only exceptions SHALL be C2, a confirmation of the user's own chord, and T1, whose words stay in Settings › Dictation › Notch. D12 SHALL keep the notice line with Choose a microphone and the status figure.

#### Scenario: Heard nothing stays reachable
- **WHEN** D12 "Halo heard nothing." closes unseen
- **THEN** the status menu's notice line offers Choose a microphone for 120 s and the dial's status figure shows it

#### Scenario: P1 after it closes
- **WHEN** D6 "Not inserted." closes after 6 s
- **THEN** the status menu shows its line for 120 s with Paste Last available

### Requirement: Homes while the status item is hidden
When Halo's status item is hidden behind the housing, homes in the notice line or Halo Needs Attention SHALL fall back to Dictations for dictation outcomes and to the main window for everything else.

#### Scenario: Hidden status item
- **WHEN** the status item is hidden and D1 closes
- **THEN** its home is the dictation in Dictations

### Requirement: Announcements have one owner
Halo SHALL post each capture-state announcement once from the dictation adapter and each notice's announcement once from the notice center, whichever surface draws it; the notch, the floating bar and the status item SHALL NOT post their own (only the notice center and the Dictations retry SHALL post announcement requests in the app). P0 and failure P1 SHALL be high priority and the rest medium.

#### Scenario: One announcement per change
- **WHEN** a dictation is inserted while the notch draws it
- **THEN** VoiceOver receives "Inserted into <app>" exactly once, without the latency

### Requirement: Listening is spoken by output route
"Listening" SHALL follow "Announce when listening starts" (Speak on headphones, tone on speakers by default; Always speak; Tone only; Never), where headphones means a Bluetooth output, the built-in headphone device or the built-in output's headphone source.

#### Scenario: Speakers without VoiceOver
- **WHEN** VoiceOver is off and the user holds Fn
- **THEN** Halo plays no sound and speaks nothing

#### Scenario: Speakers
- **WHEN** the output is the built-in speakers, the setting is With headphones, and the user holds Fn
- **THEN** "Listening" is not spoken, a short tone plays while VoiceOver is running, and the accessibility group's value is "Listening, into <app>"

#### Scenario: Headphones
- **WHEN** the output is Bluetooth headphones and the user holds Fn
- **THEN** "Listening" is spoken once at high priority

### Requirement: Capture announcement strings
The other capture strings SHALL be "No microphone input from <device>", "Dictation paused", "Writing" (only past 1 s of processing), "Inserted into <app>" and "Dictation cancelled". At the dictation key, if Halo announced anything in the previous 3 s, it SHALL post an interrupting announcement.

#### Scenario: Back-to-back dictations
- **WHEN** the user presses the dictation key 1 s after "Inserted into Notes" was announced
- **THEN** Halo posts an interrupting announcement at the key so VoiceOver stops speaking

### Requirement: A tone on speakers
With VoiceOver running and the output not headphones, the default setting SHALL play a short system tone at the dictation key instead of speaking, so the start is never silent; without VoiceOver Halo SHALL play no sound. The output route SHALL be read from a cache that device-change listeners refresh, never on the hotkey path.

#### Scenario: Route read off the hotkey path
- **WHEN** the user presses the dictation key
- **THEN** the announcer reads only the cached route and no CoreAudio property read runs on that path

### Requirement: Notices Settings
Settings › General SHALL contain a Notices section for the notch and the floating bar with Show when Halo needs attention (on), Show background notices (on) and Keep notices on screen (Standard by default), and the footer "Notices about a dictation you just made always show." P0 and P1 SHALL NOT be switchable off; a tier switched off SHALL reach only the status item and the status figure.

#### Scenario: Background notices off
- **WHEN** Show background notices is off and a model becomes ready
- **THEN** nothing is drawn at the notch

### Requirement: Announce when listening starts setting
The Notices section SHALL contain Announce when listening starts (Speak on headphones, tone on speakers by default; Always speak; Tone only; Never) with the footer "By default, Halo plays a tone on speakers: the microphone may hear VoiceOver and type its words."

#### Scenario: Always
- **WHEN** the user chooses Always speak and holds Fn with the built-in speakers as output
- **THEN** "Listening" is spoken
