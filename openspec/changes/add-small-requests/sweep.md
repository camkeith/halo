# Small UX problems: the 2026-12-07 sweep, checked 2026-12-18

Each entry of the sweep list was read against the code before anything changed. "Fixed here" means this change; "already
fixed" means an earlier change did it.

| # | Problem | Result |
|---|---|---|
| 1 | Search excerpts cut at 12 words with room left | Fixed here: excerpts hold 40 words, and the row's help shows all of them. `snippet()` centers the match, so a row cuts the words before it when the whole does not fit its two lines; otherwise the narrowest window lost the match |
| 2 | The search notice names every ignored operator, not the one typed | Fixed here: it names only what was typed. It shows only in a build that hides Notes |
| 3 | The mode picker leaves the toolbar while searching, so the search field moves | Fixed here. Calendar is its own section now, so there is nothing to disable |
| 4 | Selected rows next to each other look like separate pills | Fixed here: a run is one block with round outer corners. The inset was already fixed |
| 5 | A hallmark's mark is smaller than 14 pt and its padding is uneven | Fixed here: sized by its ink, 14 pt tall |
| 6 | A sidebar count is hard to read on the focused selection | Fixed here: on-graphite on a prominent row |
| 7 | The palette's placeholder is too faint | Fixed here: ink-3 |
| 8 | A model checkbox's check takes the system's color | Fixed here: an on-graphite check on graphite |
| 9 | Diagnostics smears under its bar and opens too short | The smear and the alignment were already fixed. Fixed here: the window opens 720 pt tall, so a healthy report fits |
| 10 | Two "Couldn't start" rows in Diagnostics have no fix, and buttons do not name the pane they open | Fixed here: Quit and Reopen on both (a model that could not start drops its hallmark, which left no room for the words), and Input Monitoring, Microphone and typing buttons name their pane, as Privacy does. The typing button in Settings › Dictation keeps "Open System Settings", because the pane's name depends on the macOS version and that view does not know it |
| 11 | The tall pill around the mark | Fixed here as D5 |
| 12 | Empty, unavailable and loading views start at another left edge | Already fixed: every state uses the same 20 pt `contentInset` |
| 13 | List columns keep their width while the title is cut | Fixed here: the other columns stop at a maximum, the title and details are wider, and a cell shows its whole text as help |
| 14 | Second lines in Settings use a faint system gray | Fixed here: each toggle's second line and the cleanup model's line use `ink-2`. Setting the style once on the pane was tried and dropped, because it also repainted system buttons and dividers |
| 15 | One model is 632.2 MB in onboarding and 0.6 GB in Settings | Fixed here: model sizes share `ModelDownloadCopy.size`. Free disk and totals stay in GB |
| 16 | Reset and Diagnostics have several names | Already settled: Privacy and Advanced share one reset, and the window is Halo Diagnostics everywhere |
| 17 | A bare commit prefix in Models | Fixed here: "Revision" comes before it |
| 18 | Transcript excerpts cut at 12 words | Fixed here with 1 |
| 19 | A fix button should land on its exact row, with a ring | Left: a new feature that touches every pane, not a bug. Fix buttons open the right pane today |
| 20 | The unavailable library should name its cause | Partly there: a full disk has its own sentence. Naming damage or a second open copy needs new store errors, so it is left for a change of its own |
| 21 | Help › Report a Problem… | Left: a new feature that reads crash reports and opens a website, so it needs its own privacy review |
| 22 | The bar's meter ignores Low Power Mode | Fixed here: at most 60 frames a second |
