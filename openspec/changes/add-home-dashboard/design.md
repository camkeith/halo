# Design: add-home-dashboard (slice 1)

Sources, outside the repository: the home-dashboard plan (`next-plans/home-dashboard`) and the owner's approved design notes (`halo-notes/home`). Where they differ, the approved parts win: Now, Needs attention, Due, Since yesterday, Today so far.

## Decisions

### D1. Overview is a view mode of Home
`LibraryViewMode.overview` is first in Home's modes and its default. Its chord is ⌥⌘0, so Timeline, List and the reserved digits do not move.

### D2. Everyone lands on Overview once
The stored `library.mode.home` is removed once (`library.homeOverviewShown`), after the calendar migration, which could have written `timeline` for somebody who never chose it. Later choices are kept.

### D3. One column, fixed order
Key and week; Now; Needs attention; Due; Since yesterday; Today so far. Reading measure, hairline rules, no cards, tiles or gold. Lengths carry units ("18 min"), never the colon form, which reads as a clock time. To check and a separate Latest part from the plan are not built: Latest is part of Today so far, and the Inbox has its own sidebar badge.

### D4. Overview reads what the window already has
The state is one pure value (`HomeOverviewState`) built from the library snapshot, the attention list, the live meeting, the calendar line and one action item stream that runs only while Overview is on screen. No timer is added. Opening a due item shows its line and plays nothing. The scroll offset is kept in the window model so Back returns to the same place. Overview stays the root under a pushed item.

### D5. One list of problems
`attentionItems(...)` returns one item per cause, worded by `NoticeCatalog`; `needsAttention(...)` is its emptiness. Causes and skip rules are unchanged.

### D6. Since yesterday
Drawn before noon until hidden. Hiding is not stored across launches. Figures count the dictations and meetings Halo still keeps.

### D7. No settings
Overview is chosen with the picker and nothing runs when it is closed.

### D8. A seam for later work
`HomeOverviewSource` answers recovered dictations from today's data. Organize work and always-on listening return `HomeReport.notTracked`, which draws no line and claims no zero.

## Risks

- Home's default changes under people who used the Timeline; one click restores it.
- The Timeline no longer shows the key and week header; both are on Overview.
- When the library cannot open, Home shows the library's Try Again and not Overview, so Needs attention is not listed there.
