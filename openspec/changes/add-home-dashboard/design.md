# Design: add-home-dashboard (slice 1)

Sources, outside the repository: the home-dashboard plan (`next-plans/home-dashboard`) and the owner's approved design notes (`halo-notes/home`). Where they differ, the approved parts win: Now, Needs attention, Due, Since yesterday, Today so far.

## Decisions

### D1. Overview is a view mode of Home
`LibraryViewMode.overview` is first in Home's modes and its default. Its chord is ⌥⌘0, so Timeline, List and the reserved digits do not move. ⌥⌘6 is reserved for this change's second slice, Insights.

### D2. Everyone lands on Overview once
The stored `library.mode.home` is removed once (`library.homeOverviewShown`), after the calendar migration, which could have written `timeline` for somebody who never chose it. Later choices are kept.

### D3. One column, fixed order
Key and week; Now; Needs attention; Due; Since yesterday; Today so far. Reading measure, hairline rules, no cards, tiles or gold. Lengths carry units ("18 min"), never the colon form, which reads as a clock time. An empty library shows the key, any part with something to say (the calendar line can have one), and the empty Home's own words with Dictation Settings…; the subtitle is then empty. To check and a separate Latest part from the plan are not built: Latest is part of Today so far, and the Inbox has its own sidebar badge.

### D4. Overview reads what the window already has
The state is one pure value (`HomeOverviewState`) built from the library snapshot, the attention list, the live meeting, the calendar line and one action item stream that runs only while Overview is on screen. The App draws the library before it opens meetings, so the stream starts again when their store arrives (`LibraryWindowModel.meetingPages` is observed). No timer is added. Opening a due item shows its line and plays nothing. The scroll offset, measured from the page's top, is kept in the window model so Back returns to the same place; a rebuilt page goes there once its due items have arrived, because before that it can be too short. Overview stays the root under a pushed item. The calendar line is drawn only when it names an event: "Nothing else today" alone is not something that is on. An event in it can open Calendar for the first time, and its place then wins over the first opening's scroll to now. Due days are compared as Gregorian days, as they are stored, whatever calendar the Mac shows.

### D5. One list of problems
`attentionItems(...)` returns one item per cause, worded by `NoticeCatalog`; `needsAttention(...)` is its emptiness. Causes and skip rules are unchanged. A microphone macOS never asked about (Not Now in setup) is not lost, and System Settings lists Halo under Microphone only once macOS asked: the row and the H1 toast then say that Halo has no access yet, and the button, Allow Microphone, asks. The hotkey's B1 notice offers the same button in that state.

### D6. Since yesterday
Drawn before noon until hidden. Hiding is stored (`library.homeYesterdayHidden`) and lasts for the rest of that day, over a quit too, as Hide Until Tomorrow says. Figures count the items Halo still keeps, by kind: dictations, meetings and notes.

### D7. No settings
Overview is chosen with the picker and nothing runs when it is closed.

### D8. A seam for later work
`HomeOverviewSource` answers recovered dictations from today's data. Organize work and always-on listening return `HomeReport.notTracked`, which draws no line and claims no zero.

## Risks

- Home's default changes under people who used the Timeline; one click restores it.
- The Timeline no longer shows the key and week header or the Teach Halo offer, which 0.0.2 drew there. The lead accepted the move on 2026-12-22: Overview is the page Home opens on, and both stay one click away.
- When the library cannot open, Home shows the library's Try Again and not Overview, so Needs attention is not listed there.
