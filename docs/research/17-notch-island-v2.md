# 17. Notch island v2: the design
Source: halo-notes/notch/design.md (2026-12-07, revision 2). Applied by openspec/changes/improve-notch-island; where that change's design.md differs (D3, D8, D14, D15), the change wins.

The implementation-ready design for Halo's notch island, version 2. It is one synthesis of two competing proposals in this folder, `design-calm.md` and `design-power.md`, judged by three independent reviewers on 2026-12-07. `design-calm.md` is the base. The grafts from `design-power.md`, and how the judges' disagreements were settled, are listed in "How this was synthesized" below.

Date: 2026-12-07. Dev Mac: MacBook Pro 16 inch, M4 Max (`hw.model` Mac16,5), built-in Liquid Retina XDR with a notch, macOS 26.1 (25B78). Repository read only, at `develop` f5c4f01.

Revision: 2026-12-07, after an independent audit (14 findings). Every finding was applied in place. Revision 2: 2026-12-07, after a second independent audit (13 findings: 1 blocking, 12 serious), also applied in place. The "Audit record" section near the end lists every finding of both audits, what changed, and what was re-checked.

Inputs:

- The sibling notes in this folder: `prior-art.md`, `geometry.md`, `controls.md`, `halo-notifications.md`, `motion.md`, `design-calm.md` and `design-power.md`.
- `DESIGN.md` (Touchstone).
- `openspec/changes/add-notch-island/` (v1 design and tasks).
- `App/Island/`, `App/FloatingBar/`, `App/StatusItemController.swift`.
- `Packages/HaloUI/Sources/HaloUI/Island/`, `.../FloatingBar/` and `.../HallmarkView.swift`.

**Scope (owner, 2026-12-07, verbatim: "wait this should just be for halo notif right now" ... "and tools").** The notch shows Halo's own notifications and Halo's own tools. It shows nothing from any other app or agent:

- no third-party apps;
- no other agents, no Coffee Chats and no Claude Code activity;
- no mirrored macOS notifications;
- no external activity API.

Section 8.3 keeps one line on that as a possible later change. Meetings and always-on capture are Halo's, but they are not built, and `add-notch-island` D17 keeps them on the floating bar. This design does not move them.

**Binding rules (Touchstone, DESIGN.md):**

- Gold means only listening or provenance.
- Controls are graphite. Nothing glows, shimmers or pulses. Springs do not overshoot.
- The mark is the thick hourglass. Motion shows state, not words.
- No text below 11 pt. No mark below 14 pt.

Evidence tags: **[H]** measured on this Mac or read in code today; **[M]** a credible source not re-verified here; **[L]** a judgement to tune on device.

---

## How this was synthesized

### Judges

| Judge | design-calm | design-power | Winner |
|---|---|---|---|
| 1 (the owner's lens) | 7 | 8 | power |
| 2 (platform correctness) | 8 | 6.5 | calm |
| 3 (Touchstone and privacy) | 8.5 | 7 | calm |
| Mean | **7.83** | 7.17 | **calm, 2 of 3** |

### Grafts every judge asked for (3 of 3)

1. **Aware leans out 10 pt per side** (power), so it is visible on macOS 26's transparent menu bar. Tuned between 4 and 10 from the macro photo.
2. **The hover caption shows the bound chord** (power), for example "Paste into Safari ⌃⌘V".
3. **The status figure in the right band** (power 4.5): one pending P2 or download progress, clickable.
4. **Verification additions** from power:
   - the Screen Recording grant for `screencapture`;
   - the `lsappinfo` frontmost check;
   - an external display set as main, placed left of and above;
   - the `notchOpen` and `notchHubOpen` signposts;
   - the glyph recognition check.

### Calm's parts that every judge kept (3 of 3)

- N and cx from widths plus `S.frame` (calm correction 1).
- 40 pt compact notice wings.
- The cleanup model out of the visible hallmark.
- The controls row at T + 8 in every layout.
- No live partial words.
- The "Keep notices on screen" setting.
- No role glyph in the notice body.

### Conflicts, settled by majority

| Question | Judge 1 | Judge 2 | Judge 3 | Settled |
|---|---|---|---|---|
| Expand spring | power's bounce 0.10 with width-then-depth stagger | bounce 0, no stagger | bounce 0, no stagger | **bounce 0, no axis stagger** (calm's `unfold`); content still arrives in two groups |
| Expanded radius and ear | power's 20 and 10 | macro-photo A/B, default 12 and 5 | same as judge 2 | **12 and 5**, with 20 and 10 as the photo alternative (O3) |
| Notice width | measured, 320 to 400 | measured, 320 to 400 | fixed 320, shorten copy | **measured, clamped 320 to 400**. Judge 3's copy-fit test and its copy shortening are also taken, so today only one catalog line grows past 320 (5.2) |
| Recent dictations hub | keep, click only; ship shelf Paste after review | not in this change | add, click only, off by default | **in this change, click only, off by default.** Shelf Paste is gated on an independent review of its insertion-path entry (4.3, 7.3 step 13) |
| Pinned keys | Esc, arrows, Return; digits behind O4 | Esc only | Esc, arrows, Return; no digits | **Esc, arrows and Return proposed** (O7), after the v1 spikes 8.4 and 8.5 pass on 26.1. No digit keys |
| Microphone | top-level slot | optional slot | slot or clickable meta row | **a fixed slot**, disabled while capturing with its reason |
| Fixed, reserved slots | (power) | graft | (implied) | **graft**: a slot that does not apply stays empty, so nothing shifts |
| One dial depth | power's single depth | accepts calm's two depths with the controls fixed | silent | **calm's depths** (172 with the last dictation, 106 without). With no live words, a capturing dial has nothing to fill 172. The controls row stays at T + 8, so a swap never moves the button under the pointer |

### Measured again for this synthesis (2026-12-07) [H]

The judges re-measured the two designs' strings. This synthesis re-ran those measurements and added the new copy. The method is `NSString.size(withAttributes:)` with the bundled Martian Mono (`Packages/HaloUI/Sources/HaloUI/Resources/Fonts/MartianMono[wdth,wght].ttf`) and the system SF Pro. The script is `/private/tmp/claude-501/s/934459589149/scratchpad/synth/m.swift` and `n.swift` (scratch, not durable).

- **The judges' figures hold.**
  - The hallmark "on this Mac · Parakeet Ultra · 0.38 s" is 264.6 pt at Martian Mono 11 / wdth 87.5.
  - With the cleanup model it is 336.1 pt.
  - M3's title is 212.3 pt (SF 13 Medium). D5's detail with "Figma" is 227.2 pt (SF 12).
- **Judge 3's cartouche finding is right, and it is worse with the other engines.**
  - The real `HallmarkView` adds 6 pt of padding per side (`Spacing.xs + xxs`), a 14 pt mark and an 8 pt gap. That is 34 pt beyond the text.
  - At wdth 87.5 the cartouche is 298.6 pt for Parakeet Ultra, 305.7 pt for "Parakeet TDT v2" (the longest engine name, `App/ModelDisplayName.swift`) and 312.9 pt for "Parakeet TDT v2 · 12.40 s". All exceed the 296 pt content width.
  - At wdth 75 (the face's narrowest, already used by `HallmarkView(compact:)`) with the mark kept, the cartouche is 278.2, 284.8 and 291.4 pt. All fit. Section 3.3 adopts that (O10).

---

## 0. Summary

1. **At rest, nothing is drawn and nothing runs.** The only cost is one tracking area on a sensor the size of the housing. The first sign of intent is **Aware**: the notch leans out 10 pt on each side and 2 pt down, to the menu bar's lower edge. While a P2 notice is unresolved, Aware shows that notice's compact form instead of the empty lean, so a problem the user missed is in the notch the next time they reach for it (5.1).
2. **There is one black shape.** It hangs from the screen edge, centred on the notch axis, with concave 5 pt ears that continue the bezel and convex bottom corners. Every state is the same nine-element path with four parameters: half-width, depth, ear and corner. This replaces v1's flask, which caused the offset and the slanted edges. N and cx come from widths plus `S.frame`, so the axis is right whatever coordinate space macOS uses for the auxiliary areas.
3. **One compact language.** The leading wing holds the mark, which is Halo's state. The trailing wing holds one reading, a glyph or a figure. A notification is a state of the same mark: an ink-3 still mark with a semantic badge. An expanded view adds a body below the compact view. Nothing that was already on screen moves.
4. **Rich only on intent.** The dial opens on a 300 ms hover dwell (armed only by fresh pointer motion, 3.5), a click, or the "Show Halo Controls" shortcut. It opens without intent only when Halo owes you an answer about something you just did (P0 and P1 notices). P2 and P3 notices appear compact and expand only on hover, click or the shortcut (5.1).
5. **Tools are icons in fixed slots, never chips.** The row has eight slots: Start (graphite), Paste, Copy, Undo AI Edit (or Paste as Spoken when history is off), Dictations or Recent, Microphone, a second-thought slot, and More. A slot that does not apply stays empty, so nothing shifts under the pointer. The name of the button under the pointer appears at once in the caption line, with its shortcut: "Paste into Safari ⌃⌘V". The controls row sits at T + 8 in every layout, nearest the pointer as it arrives from the notch.
6. **More useful, still calm.** Microphone is one click away. Undo AI Edit, or the raw words as spoken, is one hover away. Language and Cleanup are in More, one click from any app. A pending problem or a download stays reachable as one figure in the band. The hub is an opt-in shelf of the three dictations before the last one. It opens by click only, never on hover, and is off by default, with a one-click switch in More. Section 4.8 lists every tool against v1.
7. **The wings render the bar's states.** Listening fills the thick hourglass from the bottom with loudness. Writing is one gold streak looping the figure-eight in a dark hourglass. Ready fills the lower lobe and half-turns. Paused freezes with a badge. This replaces v1's waist-outward meter, dimmed ribbon and solid chamber.
8. **The fixes that matter most are in the code.** v1 drew the hull half its width left of the notch, because the live path never re-origined it. It also drew its text over app windows with no black behind it. v2 has one panel, one path function and one transform, shared by the hull, the clip, the hit test and the snapshot. A hosted test renders the real live path, which v1 never had.

---

## 1. Principles

1. **The hardware is the picture at rest.**
   - Nothing is drawn. Nothing animates. There is no display link, timer, poll or mouse monitor.
   - The notch, as Apple made it, is Halo's resting state.
2. **Grow from the notch, as one shape.**
   - The silhouette always shares the notch's axis and the screen's top edge.
   - It contains the housing. Halo never traces the housing's corners.
   - It grows and shrinks by changing four numbers on one spring. There is no second black shape, no separate card and no cross-fade between windows.
   - Apple's guidance for the island: "hug the sensor as tightly as possible and wrap content all the way around it" (WWDC23 10194, via `motion.md`) [M].
3. **Rich only on intent, or when Halo owes you an answer.**
   - A pointer passing along the menu bar never opens anything.
   - A reach that slows over the notch earns Aware. A dwell, a click or the shortcut earns the dial.
   - Older dictations (the hub) need a click or a key, never hover.
   - Halo expands without being asked only for P0 and P1 notices (section 5). P2 and P3 show compact and wait for a hover, a click or the shortcut.
   - A pointer that is already parked over the notch never counts as a reach. Only pointer motion after the latest shape or state change arms the dwell (3.5).
4. **One compact language for states and notifications.**
   - The leading wing is always the mark, and the mark is always Halo's state.
   - The trailing wing is always one reading.
   - An expanded view is "an enlarged version of the compact" (Apple HIG, Live Activities, via `prior-art.md`) [M].
5. **Stable places.**
   - A slot in the tool row always holds the same kind of action, and the row's y never changes between layouts.
   - A control that does not apply leaves its slot empty and reserved.
   - Content is laid out once at its final position. It only fades, and rises 2 pt.
6. **Icons carry the tools; words come on demand.**
   - No text chips. No truncation of controls, because there is nothing to truncate.
   - Every icon has a help tag, a VoiceOver label and a hover caption with the same words. The caption adds the shortcut.
7. **Dictation always wins.**
   - The hotkey reaches the wings within two display frames, whatever is showing.
   - No notice, dial or hub delays capture, covers the live mark, or lands on top of Ready.
8. **Never steal focus, and never be the only place.**
   - The panel is non-activating and never key. Only a tool whose job is to open a Halo window or System Settings activates anything, and its glyph or help tag says so.
   - Every notice has a durable home: the status item's notice line (120 s), Halo Needs Attention, Dictations, Settings or Diagnostics.
   - Every tool is also in the status item menu and has a shortcut slot.
   - **The status item can itself be hidden behind the housing** on a crowded menu bar (2.7, "Halo's status item behind the housing"). Then the notch's More and Control-click carry the full status menu, a capture indicator Halo draws elsewhere replaces the status item's dot, and the durable homes fall back to Dictations or the main window. Halo never assumes the status item is visible.
9. **Touchstone holds.**
   - Black hull with dark tokens.
   - Gold only for the live mark, the Writing streak, the Ready fill and the hallmark.
   - Graphite for the one primary button.
   - No glow, shimmer, pulse, scale-on-hover, blur or breathing. No spring overshoot.

---

## 2. Geometry

### 2.1 Inputs, read at runtime (never per model)

Recompute the `NSScreen` metrics (S to dcap below) on:

- `NSApplication.didChangeScreenParametersNotification`
- `NSWorkspace.screensDidWakeNotification`
- `NSWorkspace.activeSpaceDidChangeNotification`

These are cheap in-process reads. **The side gaps are different** (second audit, finding 3): they need the window list, which v1 measured at 26 ms on the first call and 15 ms at worst over 20 calls (`add-notch-island` design.md, revision 2 measurements [H]), and any AX menu bar read would add IPC with a timeout. The hotkey path's budget is 2 display frames, 16.7 ms at 120 Hz on this ProMotion panel (6.3). So the gaps are **never read synchronously before a show**. `MenuBarGaps` reads them off the main thread on triggers and caches the result:

- app activation, screen parameters, wake and space changes;
- a change to Halo's own status item frame (`NSWindow.didMoveNotification` and `didResizeNotification` on `statusItem.button.window`);
- every 5 s, only while a compact wing or Aware is showing (v1's triggers).

The hotkey path and the notice path use the cached value. When a fresh read returns a different answer, the covered bands are updated and the hit test re-runs at once (2.6). Reads also flip within minutes on this Mac: on 2026-12-07 the second audit saw 15 layer-25 windows, then none with a layer-26 window present, then 15 again with a Control Center layer-100 panel open [H, audit2 `q.swift`]. With the cache, a read changes the covered bands only after it passes the validity test below, and no read ever delays the hotkey.

| Symbol | Derivation | This Mac [H, probe 2026-12-07] |
|---|---|---|
| S | the built-in screen (`CGDisplayIsBuiltin`) whose `auxiliaryTopLeftArea` and `auxiliaryTopRightArea` are both non-nil; never `NSScreen.main` | 1728 × 1117 pt, scale 2 |
| Lw, Rw | `auxiliaryTopLeftArea.width`, `auxiliaryTopRightArea.width` | 771, 772 |
| N | **`S.frame.width − Lw − Rw`** (correction 1) | 185 |
| cx | **`S.frame.minX + Lw + N/2`** (correction 1) | 863.5 |
| top | `S.frame.maxY` | 1117 |
| H | `S.safeAreaInsets.top`; require H ≥ 20 and \|H − auxiliary height\| ≤ 0.5, else use the floating bar and log a code | 32 |
| M | `S.frame.maxY − S.visibleFrame.maxY`; 0 when the menu bar hides | 34 |
| T | content top = `max(H, M)` | 34 |
| s | `S.backingScaleFactor`; snap lengths to 1/s | 2 |
| o | overdraw past the housing, token `island.overdraw` | 1 |
| dcap | deepest allowed silhouette, `min(280, floor(S.frame.height / 4))` (correction 7) | 279 |
| gapR, gapL | free menu bar width beside the housing, **a cached variable, read off the main thread on triggers (above), never on the hotkey or notice path**, accepted only when it passes the validity test below; unknown counts as 0, and an empty or invalid read is unknown, never "all free" | **Not a property of this Mac, and unknown on both sides today.** Raw layer-25 reads on 2026-12-07, taken with Halo not running and without the validity test: 49 (nearest item at global x 1005), 25 (x 981, the first audit's read), 57 (x 1013), and three reads at 14:41 that returned no on-screen layer-25 windows at all. Under the validity test every right-side read on this Mac is unknown (below). Left: unknown |

**The gap validity test (second audit, finding 1).** v1 4.4 (a) accepts a read only when Halo's own `NSStatusItem` frame appears among the layer-25 bounds and no layer-25 window spans the housing. The second audit probed macOS 26.1 on this Mac on 2026-12-07 [H, audit2 `si.swift`, `p.swift`, `q.swift`]:

- All 15 layer-25 windows are owned by Control Center (pid 754). A test process's status item has no CG window of its own: `CGWindowListCopyWindowInfo(.optionAll)` lists none for its pid.
- On this crowded bar, a newly added status item got the in-process frame x 905 to 943 (x 911 to 943 at length 16). Both are inside the housing (771 to 956). Its `occlusionState` did not contain `.visible`, and its frame matched no layer-25 bound.

So v1's own-item match cannot succeed on this Mac as configured, and every right-side read is unknown. v1's own design.md (4.4 (a) review 2, for D8) already marked the match as unmeasured on 26.x [L]. **The designed default is therefore "both sides unknown, housing-only target"** (2.3, 2.6): both wings are wholly covered bands, and only the housing opens, hovers or dwells. A free part of a wing exists only after a valid read.

Before the change relies on the own-item match, **a first on-device spike** (7.3 step 5, "Gap spike") runs with Halo's item visible on an uncrowded bar and records whether its converted frame ever matches a Control Center bound. If it never does, the test is replaced by one that does not need Halo's item. A read is valid when all of these hold:

- at least one layer-25 window lies in the menu bar strip right of the housing (top y = 0, height ≤ M + 1);
- no layer-25 window spans the housing;
- two reads 100 ms apart agree.

The left gap stays unknown in this change; any later left-side read (the frontmost app's AX menu bar) follows the same off-main, cached rule.

**Correction 1 (to `geometry.md` 4.1).** `geometry.md` takes N and cx from `L.maxX` and `R.minX`. That assumes the auxiliary rects are in global coordinates. `motion.md` F9 found the coordinate space undocumented, and this Mac cannot tell the two apart, because its built-in screen sits at the global origin. Widths plus `S.frame`, which is global, give the same answer either way. On this Mac: 1728 − 771 − 772 = 185, and cx = 0 + 771 + 92.5 = 863.5, matching the probe [H]. Section 7.3 step 5 still runs the external-display-as-main check, placed left of and above the built-in, as confirmation.

**Detection** (`geometry.md` section 9, made fail closed). The island is allowed on S only when all of these hold:

- S is built-in.
- Both auxiliary areas are present.
- N > 0, H ≥ 20, and H matches the auxiliary height.
- **`hw.model` is a known notched model** (`knownNotchModels`), **or** "Show Halo in" is Notch. The list is the notched built-in identifiers from Apple's "Identify your MacBook Pro model" and "Identify your MacBook Air model" pages, as `geometry.md` 2.4 transcribes them: MacBookPro18,1 to 18,4, the notched Mac14,x, Mac15,x and Mac16,x laptops (Mac16,5 measured here [H]), Mac17,2 to 17,9 and Mac18,1 [M]. The change re-reads both Apple pages when it starts and records each id with its source. An unknown id, including a new id inside a known family, gets the floating bar on Automatic.
- **Second check:** `hw.model` is not on `systemIslandModels`, the short deny list of Macs that draw their own island. It starts as Mac17,10 to Mac17,13, the October 2026 MacBook Pro, which is inferred from the MacRumors launch report and unconfirmed on hardware [M] (v1 task 13.5). The deny list wins over "Show Halo in: Notch", because a second black shape over Apple's island is never right.
- **Runtime probe (planned, after task 13.5).** When 13.5 reads a system-island Mac, it records whether `safeAreaInsets`, the auxiliary areas, or a WindowServer-owned window over the housing differ from a plain notch. If one of them reliably differs, it becomes a third check that runs on every Mac, so a future island is caught even when its id is missing from both lists.

Why fail closed: `geometry.md` 9 kept only a deny list, so "unknown future models with a notch then work on day one". The same rule fails open for the case that matters more. A 2027 Mac that draws its own island, or a system-island id outside the guessed range, would get Halo's black shape drawn over Apple's island until a Halo update shipped. Under this rule an unknown Mac gets the floating bar, and Settings › Show Halo in says why: "Halo hasn't been checked on this Mac's notch yet. Choose Notch to use it." The cost is that a new notched Mac without an island also starts on the bar until a Halo update adds its id.

This replaces v1's allowlist, which admitted a notchless Mac14,7 and left out the 2021 MacBookPro18,x and every 2025 and 2026 model [H, `geometry.md` 2.4]. The new list is still an allowlist, but it is built from Apple's pages and backed by the runtime test, so neither of those v1 errors can recur.

### 2.2 One shape family

Shape-local coordinates put the origin at (cx, top), with x to the right and y down. The housing is the rect `[−N/2, N/2] × [0, H]`.

The path is `geometry.md` 4.2 unchanged. It always has nine elements:

1. move to (−w − e, 0)
2. left ear: concave cubic
3. left wall
4. bottom-left corner: convex cubic
5. bottom edge
6. bottom-right corner
7. right wall
8. right ear
9. close along the screen edge

Cubic controls use k = 0.5522847498. Clamps are applied in order:

1. w ≥ N/2 + o
2. d ≥ H
3. e ≤ d/2
4. r ≤ min(w, d − e)
5. snap w and d to 1/s

Invariants (tested):

- Exactly nine elements.
- The bounding box is centred on x = 0 to within 1/s.
- The housing is inside the path in every visible state.
- No segment runs backwards.

The walls are always vertical, so no pair of (w, d) values can form v1's trapezoid.

### 2.3 Sizes per state (this Mac: N 185, H 32, M 34, T 34; the side gaps are variables)

The extent past the housing edge on one side is **X = w + e − N/2**. A state covers **max(0, X − g)** of the menu bar on a side whose measured gap is g. The coverage columns below are worked examples at the gaps read on 2026-12-07 and at 0 (unknown). They are not guarantees: the gap changes whenever a status item is added, removed or resized (a text or timer item, for example). **The 25, 49 and 57 columns overstate what the shipped rule sees.** They come from raw reads taken with Halo not running and without the validity test (2.1). Under that test, every read on this Mac today is unknown, so **only the g = 0 column applies here**, and it is the designed default.

| State | w (half, walls) | d | e | r | Wall to wall | Ink at the top edge | X | Covers at g = 0 / 25 / 49 / 57 |
|---|---|---|---|---|---|---|---|---|
| Rest | none | | | | nothing drawn | | 0 | 0 |
| **Aware** | N/2 + o + 10 = 103.5 (while a P2 is unresolved, Aware takes the compact notice row below, 5.1) | min(H + 2, max(M, H)) = 34 | 5 | 10 | 207 | 217 | 16 | 16 / 0 / 0 / 0 |
| **Compact, capture** | N/2 + o + 56 = 149.5 (width never changes, also under the hover acknowledgement) | H = 32 (T + 6 = 40 under the hover acknowledgement, 3.5) | 5 | 10 | 299 | 309 | 62 | 62 / 37 / 13 / 5 |
| **Compact, notice** | N/2 + o + 40 = 133.5 (139.5 under the hover acknowledgement: +6 per side) | H = 32 (T = 34 under the hover acknowledgement) | 5 | 10 | 267 (279 hovered) | 277 (289 hovered) | 46 (52 hovered) | 46 / 21 / 0 / 0 (hovered 52 / 27 / 3 / 0) |
| **Expanded, notice** | Wx/2, Wx = clamp(measured, 320, 400) | T + 56 = 90 | 5 | 12 | 320 to 400 | 330 to 410 | 72.5 to 112.5 | 72.5 to 112.5 / 47.5 to 87.5 / 23.5 to 63.5 / 15.5 to 55.5 |
| **Dial, with the last dictation** | 160 | T + 138 = 172 | 5 | 12 | 320 | 330 | 72.5 | 72.5 / 47.5 / 23.5 / 15.5 |
| **Short dial** (no text shown) and **capturing dial** | 160 | T + 72 = 106 | 5 | 12 | 320 | 330 | 72.5 | as the dial |
| **Hub** (n shelf rows) | 160 | T + 146 + 28n = 264 for n = 3 | 5 | 12 | 320 | 330 | 72.5 | as the dial |

**When the gap is smaller than the shape (g < X).** This is decided, not left to chance:

- **Compact states and Aware (capture wings, notice wings, Aware):** the **covered band** on that side, every point with |x| > N/2 + g and y ≤ M, is **click-through** and does not count for hover. Halo still draws black there (the shape stays symmetric), but a click reaches the status item or app menu underneath, and a pointer there arms no dwell and no hover acknowledgement. The housing and the free part of each wing stay Halo's targets. **Both sides unknown is the designed default, not an edge case** (second audit, finding 1): on this Mac today every gap read is unknown (2.1), so both wings beyond the housing are wholly covered bands, and only the housing opens a compact state, gives the hover acknowledgement or arms a dwell. A free part of a wing exists only on a side with a valid read. This is O9's default.
- **Expanded states (notice, dial, hub):** the coverage is accepted. They open only on intent or for a P0 or P1 answer Halo owes, and they close on a click outside or on the band (R1).

Generic rules:

- **Expanded width.** w = max(N/2 + o + current wing, Wx/2), where Wx is 320 for the dial and the hub and the measured notice width for a notice.
- **Side limit.** w + e ≤ N/2 + min(Lw, Rw) − 8.
- **Depth limit.** d ≤ dcap.
- **Shelf rows.** n = clamp(floor((dcap − T − 146) / 28), 0, 3). On this Mac, floor(99 / 28) = 3. On a 13 inch Air at its default "looks like" 1470 × 956 [M], dcap = 239 and n is about 2 [L, its T is unmeasured]. With n = 0, Recent opens Dictations instead.
- **Pixel alignment.** cx is 863.5 here, a whole device pixel at 2x, so walls at cx ± w land on pixels whenever w is a multiple of 0.5.

**Corrections and decisions relative to `geometry.md` 4.3:**

- **Correction 2: one expanded width.** The dial, the hub and every notice are 320 wide. A notice grows past 320 only when its measured text needs it (cap 400).
  - With one width, a notice that replaces the dial in place does not move its edges, and the trailing slots line up (section 4.2).
  - 320 is also the floating bar's notice card width (DESIGN.md), so both renderers show the same card.
  - After the copy changes in 5.2, the only catalog line wider than the 228 pt text column at 320 is M4's title (229.5 pt), which gives a 322 pt notice.
- **Correction 3: radii from existing tokens.**
  - Ears are 5 in every state (`island.ear`). The ear is the joint with the bezel, so it should not change when the content grows.
  - Bottom corners are 10 compact (`island.wingRadius`) and 12 expanded (`island.bodyRadiusOpen`, Touchstone xl).
  - The content inset is 12. Under DESIGN.md's concentric rule ("when the inset is 12 or more, the child uses its own role radius"), the 8 pt buttons are correct without a new radius token.
  - The macro photo (7.3 step 3) is the tiebreaker. If 12 reads boxy beside the hardware, the owner may adopt radius 20 and an expanded ear of 10 (power's proposal, O3).
- **Correction 4: compact notice wings are 40, not 56.**
  - The mark needs 8 + 18 + 12 = 38.
  - A trailing glyph or "62%" needs 6 + 16 to 22 + 10 ≤ 40.
  - A timer ("00:00" in mono-timer 12 at wdth 87.5, about 39 pt [H]) needs 56.
  - Capture keeps 56 from the first frame, because width must not change while you speak (DESIGN.md bar rule).
  - 40 is the narrowest wing that holds the mark and one reading, so a compact notice covers 16 pt less of the menu bar than a 56 pt wing would, whatever the gap. A notice wing needs X = 1 + 40 + 5 = 46 pt; when the measured gap is smaller, its covered band is click-through (above). No claim is made that a notice never covers a status item.
- **Correction 5: the dial is controls-first.** It is 172 deep with the last dictation and 106 without, against v1's 186. The 172 includes the real 20 pt `HallmarkView` cartouche, where `design-calm.md` drew a 16 pt line.
- **Correction 6: Aware is +10 per side,** not +4, so it is visible on macOS 26's transparent menu bar. X = 1 + 10 + 5 = 16, which clears every raw gap read on this Mac (25 to 57); a smaller or unknown gap makes its covered band click-through, which with today's unknown reads (2.1) means only the housing takes the pointer. The photo tunes it between 4 and 10 (O11).
- **Correction 7: the depth cap is `min(280, floor(height / 4))`,** not `min(240, …)`, so the hub's three rows fit on this Mac. The shelf drops rows to fit rather than the shape growing past the cap.
- **Decision: one spring on all four parameters.** `motion.md` 3.3 stages width, then height, 60 ms apart. That fixed v1's flask, which made trapezoid frames. The one-family shape cannot form a trapezoid, so the stagger buys nothing, and it doubles the keyframe sets. Width and depth move together. Only the content trails (section 3.4).

### 2.4 Colour and finish

- The fill is `island-hull` `#000000`, opaque, in both appearances (v1 owner decision 2).
  - On XDR, true black next to the bezel turns local dimming off, so the shape and the bezel read as one object [M].
  - Any lift (Lydite, glass, a gradient) shows a seam at the housing.
- The compact band (y ≤ H) has no shadow and no stroke, because the hardware casts none.
  - Expanded shapes carry one static popover shadow (DESIGN.md: 0 8 24 at 14 percent), set as a `shadowPath` below y = T only, after the shape settles.
  - Under Increase Contrast, a 1 pt `border-hc-dark` keyline runs below y = T only. It never runs along the screen edge or the housing.
- Nothing is drawn inside the housing rect grown by 2 pt. The camera hides those pixels, but screenshots and recordings do not.
- SDR only (`wantsExtendedDynamicRangeContent` off). EDR gold on black reads as a glow.
- macOS 26 draws the menu bar transparent by default (`prior-art.md` 1.5, MacRumors 2025-06-23) [M]. On a light wallpaper, every edge of the shape is fully visible. This is why the ears and the axis must be exact, and why section 7.3 tests light and dark wallpapers.

### 2.5 Window

One `NotchPanel` per allowed screen replaces v1's canvas, body and sensor windows (`geometry.md` 6). A housing-sized sensor window is the only other one.

| Property | Value |
|---|---|
| Style | `[.borderless, .nonactivatingPanel]`; `canBecomeKey` and `canBecomeMain` false; `hidesOnDeactivate` false; `isMovable` false; `constrainFrameRect` returns the frame unchanged; clear, no window shadow |
| Level | `NSWindow.Level.mainMenu + 3` = 27: above the menu bar (24) and status items (25), below pop-up menus (101) [H, measured levels in `geometry.md` 3] |
| Collection | `[.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]` |
| Frame, set once per screen change, never per frame | Pw = 2·(200 + 5) + 2·24 = **458**; Ph = min(dcap, T + 146 + 84) + 24 = **288**; origin (cx − Pw/2, top − Ph) = (634.5, 829). 458 pt is 916 px, even, so the origin lands on device pixel 1269 |
| Content | one flipped view. Its origin is the panel's top-left, y down, so the only transform from shape-local coordinates is `translate(Pw/2, 0)` |
| Hull | a `CAShapeLayer` in a plain sublayer that fills the panel bounds. Never set `isGeometryFlipped` on a view's backing layer. `path = SilhouettePath.make(…).copy(using: toView)`, both as the model value and in every keyframe |
| Content | SwiftUI in an `NSHostingView`, masked by a `CAShapeLayer` built by the same function, so content can never leave the black |
| Tooltips | `allowsToolTipsWhenApplicationIsInactive = true` |
| Mouse | `ignoresMouseEvents = true` by default (2.6) |
| Sharing | `sharingType = .none`, like the bar. "Hide while presenting" applies, as on the bar. No promise that it never appears in a capture. **Exception, Debug only:** under `-HaloNotchOverlay YES` (the overlay and screenshot axis runs, 7.3 steps 3 and 4) the panel sets `.readOnly`, so `screencapture` is not asked to leave it out |

**Why the hull stays on Core Animation.**

- The hotkey path must commit the first wing frame and `CATransaction.flush()` before capture starts (v1 D4).
- Render-server keyframes keep animating through a blocked main thread. A SwiftUI `Shape` whose `animatableData` is recomputed per frame would not.
- `KeyframeSampler` and `IslandMovement` already sample the analytic spring.
- SwiftUI is used only for content inside the mask.

### 2.6 Hit-testing: what you see is what you hit

- **At rest:** only the sensor takes events.
  - It is an N × H window at (cx − N/2, top − H) = (771, 1085), alpha 0.01, level 27.
  - Its `.activeAlways` tracking area feeds `HoverGate`. Nothing else runs.
- **While any shape is visible** (Aware, compact or expanded):
  - Install a local and a global monitor for `.mouseMoved`, `.leftMouseDown`, `.rightMouseDown` and `.leftMouseDragged`. Global monitors need Accessibility only for key events (Apple, `addGlobalMonitorForEvents`, via `geometry.md`) [M].
  - Each event costs one point-in-path test against the cached nine-element path. Flip `panel.ignoresMouseEvents` only when the answer changes.
  - **Also re-test without an event** (second audit, finding 4). The shape can change under a still pointer: a P0 or P1 unfold, capture wings appearing under a parked pointer, a retract, `BodyClickGate` opening at 242 or 300 ms, or a gaps refresh that changes the covered bands. After any of these, a stale `ignoresMouseEvents` either lets a click on a freshly drawn action fall through to the app underneath, or keeps a click where the black just left on Halo's clear panel. So the same point-in-path test also runs with `NSEvent.mouseLocation` and `NSEvent.pressedMouseButtons` at every target-shape commit, at settle, when `BodyClickGate` opens, and after a gaps refresh. v1 already re-sampled the pointer on such edges (`App/Island/IslandHost.swift` lines 613 and 709 [H]). These re-tests flip hit-testing only; they never arm a dwell (3.5).
  - Remove both monitors when the shape returns to rest.
- **A click on black goes to Halo, except in a covered band.**
  - In a compact state, a click on the housing or on the free part of a wing opens the expanded view. A click in the covered band of a compact state or Aware (2.3: |x| > N/2 + g on that side) passes through to the status item or app menu underneath. With both sides unknown, the designed default and this Mac's state today (2.1), the housing is the only compact target.
  - In an open dial or hub, a click on the band beside the housing closes it, except on the status figure (4.5).
  - A click outside the black closes an expanded view and still reaches its target.
- **v1 rule 4.4 (c) returns, widened (O9).** The first draft of v2 dropped v1's click-through wings, on the grounds that the notice wings cleared the gap on this Mac. The audit re-read the gap at 25 pt (2.1), which made that false: at that gap a compact notice covers 21 pt and compact capture 37 pt. So the covered band is click-through in every compact state and in Aware, whenever the measured gap is smaller than the shape. The point-in-path test subtracts the covered bands, which are recomputed whenever the cached gaps change (2.1), never by a synchronous read before a show. People aim at their status items from memory even when black is drawn over them, so the click must still land.

### 2.7 Detection, environments and the floating bar fallback

```
island on S  ⇔  S is built-in ∧ both auxiliary areas non-nil ∧ N > 0 ∧ H ≥ 20 ∧ |H − aux height| ≤ 0.5
              ∧ hw.model ∉ systemIslandModels
              ∧ (hw.model ∈ knownNotchModels ∨ "Show Halo in" = Notch)
              ∧ "Show Halo in" ≠ Floating bar
              ∧ (the pointer is on S ∨ "Show Halo in" = Notch)
```

The rule picks the surface. Whether that surface draws anything is the next table: while presenting, neither the notch nor the floating bar draws. The `knownNotchModels` clause makes the rule fail closed for hardware Halo has not seen (2.1, R5).

| Case | Surface |
|---|---|
| Notched built-in, pointer on it | the notch |
| An external display holds the pointer (lid open) | the floating bar on that display, unless "Show Halo in" is Notch |
| A Mac with no notch, clamshell, mirroring with nil auxiliary areas, a notch under 20 pt, a Mac that draws its own island | the floating bar |
| A notched Mac whose `hw.model` is not in `knownNotchModels` | the floating bar on Automatic; the notch only when "Show Halo in" is Notch (and never on a `systemIslandModels` id) |
| A full-screen app on the notched screen | the notch on the black band. Open is click only. Aware draws a static 1 pt `border-dark` (`#6d7370`, 4.3:1 on black) lower edge, so it is visible on black |
| Menu bar auto-hide (M = 0, T = H) | the notch. Open is click only. Expanded content starts at H. Aware draws the same `border-dark` lower edge |
| **Presenting** (defined as DESIGN.md does: the automatic share signal while "Hide automatically while presenting" is on (default on), if the week-one spike finds a reliable signal; or the manual "Hide While Presenting" mode, turned on from More, the status menu or its shortcut) | **nothing is drawn in the notch, P0 included,** and the sensor is off. The floating bar hides too. Dictation still works; the status item shows the capture dot and the attention state, and the menu line keeps every notice's text. When the status item is itself hidden behind the housing, the fallback below applies instead (O16). Halo never draws C1 or any other farewell frame when it hides for presenting, because the screen may already be shared. `sharingType = .none` is only a request (DESIGN.md; Apple forum thread 792152) |
| Hidden for 1 hour or until relaunch | nothing at rest; P0 still shows, because the user just pressed the key and is not presenting (5.3 rule 7) |
| The lock screen | hidden |
| A surface change mid-utterance | deferred to the next state boundary |
| A notice in flight | stays on the surface it was posted on until it closes; it never hops between the notch and the bar (5.3 rule 10) |

**The floating bar fallback** keeps DESIGN.md's placement, sizes and fourteen states unchanged. Two changes only:

- Its notice card (320 × 56) renders the same `HaloNotice` (5.1). That ends v1's two catalogs, which disagreed on "heard nothing" (`halo-notifications.md` F11).
- Writing and Ready already use the streak and half turn there.

The dial and hub have no bar equivalent. On the bar, tools live in the status item menu and the shortcuts (Q9).

**Halo's status item behind the housing (second audit, finding 2).** Principle 8, this section's presenting row, S15, 4.1 rule 7 and 4.7's menu parity all lean on the status item. macOS can park it where nobody can see it: on 26.1 with a full right side, a new status item was placed at x 905 to 943, behind the housing (771 to 956), with `occlusionState` not containing `.visible` [H, audit2 `si.swift`, 2026-12-07]. When Halo's item is parked there, Halo has no capture indicator of its own while presenting or hidden (only the system microphone indicator), notice text and tools have no home besides the notch, and Settings and Quit cannot be reached from the menu bar.

- **Detection.** `StatusItemPlacement` checks Halo's `statusItem.button.window.frame` on screen changes and on that window's move and resize notifications. The item counts as hidden when the frame, in global coordinates, intersects the housing rect grown by 1 pt, or lies outside the menu bar strip of the screen it is on. It does not use `occlusionState`, which is reported unreliable for status items on macOS 27 (Apple Developer Forums thread 836113, as cited by `add-notch-island` design.md 4.4) [M].
- **When it is hidden:**
  1. More (4.6) and a Control-click on the notch carry the **full status menu**, including Settings… and Quit Halo, not only the tool rows.
  2. Presenting and Hidden fall back to a **visible indicator Halo draws**, rather than nothing. Proposed default (O16): while a dictation captures, the floating bar shows its push-to-talk state (112 × 36, the live mark and no label, no words and no names); at all other times nothing. The owner may instead accept the system microphone indicator alone.
  3. Settings › General and Diagnostics show "Halo's menu bar icon is hidden behind the camera" (262.3 pt at SF 11 [H]) with the System Settings › Menu Bar link (`arrow.up.forward.app`, activates System Settings).
  4. `NoticeCenter`'s durable home falls back: notices whose home is the menu line or Halo Needs Attention go to Dictations (dictation outcomes) or the main window (everything else), so every notice keeps a reachable home.
- Tests: a unit test with an injected status item frame inside the housing asserts the four fallbacks; 7.3 step 5 runs it on a crowded bar.

---

## 3. States, sketches and motion

### 3.1 How to read the sketches

These sketches use the real proportions:

- **One column is 4 pt. One row is 8 pt.** A monospace cell is about 1:2, so shapes keep their true aspect.
- The ruler ticks every 100 pt. The middle tick is the notch axis, cx = 863.5.
- The generator rasterises the exact silhouette (ears, corners) at this Mac's metrics. Script: `/private/tmp/claude-501/s/934459589149/scratchpad/synth/sk.py`, built on `design-calm.md`'s `sketch.py` (scratch, not durable).

Legend:

| Glyph | Meaning |
|---|---|
| `H` | hardware housing (camera) |
| `#` | Halo's black |
| `.` | menu bar strip (34 pt) |
| `s` | status items, drawn where the first probe found them (nearest at x +141.5, a 49 pt gap). The gap is a variable (2.1, 2.3): at the audit's 25 pt read the nearest item starts at x +117.5, under the compact capture and notice wings, whose covered band is then click-through |
| blank | app content |
| `~` | pads a text span to its **measured** width on this Mac, so every text extent is true |
| `{MK}` | live mark, 18 pt |
| `{mk}` | idle mark, ink-3 |
| `{M!}` | ink-3 still mark with a semantic badge (a filled role symbol inside a 1.5 pt `island-hull` knockout ring, 5.1) |
| `{hm}` | the hallmark's 14 pt gold mark; `[ … ]` around it is the 20 pt cartouche |
| `[ Start  ]` / `[ Insert ]` | 40 × 28 graphite primary |
| `[ ins ]` `[ cpy ]` `[ und ]` `[tray ]` `[ mic ]` `[ pau ]` `[  x  ]` `[ ->  ]` `[ ... ]` | 28 × 28 icon buttons: Paste, Copy, Undo AI Edit, Dictations, Microphone, Pause, Cancel or Close, an action that opens System Settings, More |
| `[=rec=]` | Recent, pressed while the hub is open |
| `( mic )` | a disabled button |
| `[ins] [cpy]` | 24 × 24 shelf row buttons |
| `[cb]`, `[tb]` | a 16 pt trailing glyph (`doc.on.clipboard`, `tray.and.arrow.down`) |

A 28 pt button spans 3.5 rows. It is labelled on the row of its centre.

### 3.2 Compact states

**S0 Rest.** Nothing is drawn. The sensor is the housing.

```
              |                        |                        |                        |                        |
  0 .....................................HHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHH............ssssss......ssssss......s
  8 .....................................HHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHH............ssssss......ssssss......s
 16 .....................................HHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHH............ssssss......ssssss......s
 24 .....................................HHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHH............ssssss......ssssss......s
 32
```

**S1 Aware.** The notch leans 10 pt toward the pointer on each side and reaches the menu bar's lower edge (32 to 34 pt). It shows no content and makes no sound or haptic, **except while a P2 notice is unresolved:** then Aware renders as that notice's 40 pt compact form (S8: the badged ink-3 mark and its trailing glyph), so a P2 the user missed is in the notch whenever they reach for it (5.1). Nothing is drawn at rest either way.

```
              |                        |                        |                        |                        |
  0 ..................................###HHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHH###.........ssssss......ssssss......s
  8 ..................................###HHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHH###.........ssssss......ssssss......s
 16 ..................................###HHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHH###.........ssssss......ssssss......s
 24 ..................................###HHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHH###.........ssssss......ssssss......s
 32
```

- Enter: `detent` (duration 0.16, bounce 0; 95 / 99.5 percent at 121 / 189 ms [H, solver]).
- Exit: `detent`, after the 100 ms exit grace.
- v1's peek was invisible: a 2 pt drop and no side growth (`motion.md` F6).
- 10 pt is 20 device pixels per side, readable on a light or a dark transparent bar. The photo tunes it between 4 and 10 (O11).
- On a black band (full screen, auto-hide), Aware also draws a static 1 pt `border-dark` (`#6d7370`, 4.3:1 on `island-hull` black) lower edge; under Increase Contrast it is `border-hc-dark` (`#8c928f`, 6.6:1). `rule-dark` (`#2c322f`, 1.6:1) is never used in the island: `tokens.json` gives `rule` "no contrast duty", and this edge is the state's only visible cue on black.
- Aware arms only on fresh pointer motion (3.5). A pointer parked in the sensor when the notch returns to rest does not trigger it.

**S2 to S7 Capture, compact (wings 56).** This is one silhouette for every capture state. Only the two readings change.

```
              |                        |                        |                        |                        |
  0 .......................##############HHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHH##############ssss......ssssss......s
  8 .......................########{MK}##HHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHH##00:00~~~~~##ssss......ssssss......s
 16 .......................##############HHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHH##############ssss......ssssss......s
 24 .......................##############HHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHH##############ssss......ssssss......s
 32
```

The 18 pt mark sits 6 pt from the housing ("snug against the camera", Apple HIG via `prior-art.md`) [M]. The trailing reading starts 6 pt from the housing.

| State | Leading (the mark) | Trailing (one reading) | Enter | While shown | Exit |
|---|---|---|---|---|---|
| S2 Warming | The ribbon draws on from the waist, determinately, as the model loads | `00:00` timer, ink-2 | wings on `morph` (0.28, bounce 0; 211 / 331 ms) within two display frames of the hotkey; `drawOn` 220 ms | determinate draw-on | to Listening when ready; audio is kept throughout |
| S3 Listening | **The bar's rendition (O4):** the thick hourglass fills from the bottom with smoothed loudness (15 ms attack, 120 ms release), matte two-stop gold, over a 45 percent ghost on black (v1 owner decision 3) | for the first 5 s a destination glyph, ink-2: `character.cursor.ibeam` (into a field) or `tray.and.arrow.down` (no field, saving to Dictations); then the timer, which swaps on `quick` 140 ms | `morph` | meter on the display link; paused after 300 ms of silence | to Writing or Paused |
| S4 No input (2.5 s of digital silence) | the ribbon at the ghost only | `mic.slash`, ink-2 | cross-fade `quick` | still | cross-fade back |
| S5 Paused | the level freezes and fades to ink-3 over 180 ms while the 9 pt pause badge slides onto the mark's corner | frozen timer | `quick` | still | Resume reverses it |
| S6 Writing | **The bar's rendition:** an ink-3 hourglass; after 150 ms one gold streak with a tapered tail loops the figure-eight (about 1.4 s, linear) for exactly the processing time. Until 150 ms the ribbon holds its fill, so sub-second results never flicker | timer frozen | none (the hold covers it) | the streak is a render-server `CABasicAnimation` on `lineDashPhase`, as `HourglassMarkView` does; no display link | Ready, or a P1 notice |
| S7 Ready | the lower lobe fills gold and the mark makes one 180 degree turn in 240 ms; the fill stays in the lower lobe | the latency figure `0.38 s` (Martian Mono 11, ink-2, not gold) stamps in with `stamp` 90 ms at the turn's start, when "Show the latency after each dictation" is on | at paste dispatch | `hold` 240 ms after the turn | wings `land` 180 ms (ease-out 0.2, 0, 0, 1) into the housing; the readings fade before they reach it (`RiderFade`). Total about 660 ms, and nothing waits on it |

**O4, the bar's renditions in the island.**

- Writing and Ready use the floating bar's renditions, not v1's dimmed ribbon with a solid chamber.
- DESIGN.md's Motion section defines Writing as "one gold streak looping the figure-eight in a dark hourglass" and Ready as "fills the lower lobe and half-turns". One compact language should have one rendition per state, on both surfaces.
- The island keeps its 45 percent ghost, because black needs more ghost than the bar's well. The struck figure stays ink-2.
- Listening fills from the bottom like the bar. This replaces v1's waist-outward fill (v1 owner decision 20), so `MeterRibbon` goes (7.1).
- It also retires v1 owner decision 15 (the dimmed ribbon) and the Strike's chamber step. `stamp`, `hold` and `land` from v1 owner decision 5 stay.
- It needs a DESIGN.md Decisions Log row.

**S8 Notice, compact (wings 40).** This is a P2 or P3 notice at rest, here L1 "Recovered 1 dictation.": an ink-3 mark with an info badge, and the `tray.and.arrow.down` glyph.

```
              |                        |                        |                        |                        |
  0 ...........................##########HHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHH##########..ssssss......ssssss......s
  8 ...........................####{M!}##HHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHH##[tb]####..ssssss......ssssss......s
 16 ...........................##########HHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHH##########..ssssss......ssssss......s
 24 ...........................##########HHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHH##########..ssssss......ssssss......s
 32
```

- Enter: `morph`.
- P3 holds 4 s, then leaves on `retract` (0.22, bounce 0; 166 / 260 ms).
- **P2 stays compact for its whole life** (6 s), exactly like P3 but with its role badge and a longer hold. It expands into S9 only on a hover dwell, a click on the free part of the wing or the housing, or the "Show Halo Controls" shortcut. After it retracts it stays reachable as the status figure (4.5) and as Aware's compact form (S1) until it is resolved, and it is re-posted once when the user returns from idle or unlocks (5.3 rule 6). It never unfolds on its own: an expanded notice is 320 pt wide and 90 pt deep, covers status items and the browser tab strip, and would put text at the top of the screen at a moment the user did not choose.
- Under the pointer, the compact notice gives the hover acknowledgement (3.5): the wings lean out 6 pt per side, the shape deepens to T, and the trailing glyph cross-fades to `chevron.down`.
- The mark never animates in a notice. It is a still, in ink-3, never gold.

### 3.3 Expanded states

**S9 Notice, expanded** (320 × 90 here). The compact content stays exactly where it was. The body adds a title, a detail and one action, with a close button. This example is D5 with the longest common app name, at its measured width (title 224.1 pt), so it stays at 320.

```
              |                        |                        |                        |                        |
  0 ....................#################HHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHH#################s......ssssss......s
  8 ....................###########{M!}##HHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHH##[cb]###########s......ssssss......s
 16 ....................#################HHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHH#################s......ssssss......s
 24 ....................#################HHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHH#################s......ssssss......s
 32                     ################################################################################
 40                     ################################################################################
 48                     ###Halo can't type into Microsoft Word.~~~~~~~~~~~~~~~~~~~~###[ ->  ]#[  x  ]###
 56                     ################################################################################
 64                     ###Copied. Allow it in System Settings.~~~~~~~~~~~~~~###########################
 72                     ################################################################################
 80                     ################################################################################
 88
```

Body anatomy (y from the screen top, this Mac):

| Element | y (pt) | Position and style |
|---|---|---|
| Insets | | 12 left and right |
| Action and close buttons | T + 8 to T + 36 | the second-thought slot and the last slot (4.2): the action, 28 pt, then 4 pt, then close (`xmark`, "Close", 28 pt, ink-2) |
| Title | T + 8 to T + 26 | SF 13 Medium, ink-dark |
| Detail | T + 26 to T + 42 | SF 12, ink-2-dark |
| Bottom inset | to T + 56 | 14 pt |

- The text column is Wx − 24 − 60 − 8: 228 pt at 320.
- Wx = clamp(ceil(max(title, detail)) + 92, 320, 400), measured with the real strings at post time. App names middle-truncate at 90 pt and device names at 160 pt [L] before measuring.
- The button row sits at the same y as the dial's controls (T + 8). At 320 the action and close line up with the dial's slots 7 and 8.
- There is no semantic glyph in the body. The badge on the mark directly above carries the role by its outline and its inner glyph (5.1: a filled circle with "i", a filled triangle with "!", a filled octagon with "×", each inside an `island-hull` knockout ring), which serves Differentiate Without Color with no second icon, and gives the text 24 pt more room.

**S10 Dial at rest, with the last dictation** (320 × 172). Opened by a click on the housing, by the shortcut, or by a hover dwell within 120 s of the dictation (the menu line's window). A download is in progress, so the band shows the status figure "62%".

**When the last dictation's words are shown (privacy rules, binding).**

- **Hover shows words only while they are fresh.** A hover dwell opens S10 within 120 s of the dictation. After that, a hover opens the short layout (S11) with Paste, Copy and slot 4 still armed and the meta row "Slack · 14:02", but no text and no hallmark. A click or the shortcut always opens S10. The words then appear at the top of the screen only when the user just made them or asked for them. (O13.)
- **Never for a password field.** A dictation whose outcome is `notInserted(.secureField)` is never shown in the notch. The dial uses the short layout (S11) with the meta line "Not typed into a password field", and slots 2 to 4 stay empty. Its hub row reads "Password field · 14:02", with no preview and no Paste or Copy. This matters because the words are kept today: in `DictationController.deliver`, `historyTranscribed` and then `keep(cleaned, …, cancelled: false)` run before insertion, and `TextInserter`'s `.refused` route produces `notInserted(.secureField)` only afterwards [H, `DictationController.swift` about lines 1013 to 1023, `TextInserter.swift` line 201]. So when focus is in a password field at insertion time (a push-to-talk target read at release, or hands-free focus moving into a secure field), `LastTranscript` and history both hold the spoken text. (A secure field found at key-down is already safe: `DictationMachine` cancels without keeping anything, `Hotkeys/DictationMachine.swift` line 193 [H].) **Recommended controller change in the same OpenSpec change:** on `.refused`, drop the words from `LastTranscript` (or mark it `secure`, which Paste Last ⌃⌘V and Copy Last refuse), so the status menu and the chords cannot paste them into another app either. Whether history should keep those words at all is owner question Q11.
- **The hub must know a password-field dictation from the store, not from memory (second audit, finding 9; blocking).** The hub is filled from the store (`dictationSummaries(before:limit:)` into `DictationSummary`), not from `LastTranscript`, and today the store cannot tell: `DictationHistory.outcomeCode` maps every `.failed(.notInserted)` to `.held` (`App/Dictations/DictationHistory.swift` lines 146 to 155 [H]), so focus changed, paused too long, interrupted and secure field all become one code, and `DictationOutcomeCode` (`Packages/HaloData/Sources/HaloData/DictationRecord.swift` lines 12 to 20 [H]) has no secure case. Without a fix, one more dictation moves the password's words from "last" into the shelf, as a one-line preview at the top of the screen with a hover Copy (and Paste after the gate); a relaunch does the same, because `LastTranscript` lives only in memory. **Required in the same change:**
  - add `DictationOutcomeCode.heldSecure`, written by `outcomeCode` for `.notInserted(.secureField)`. The `outcome` column is TEXT, so this is a new enum value, not a schema change. Readers decode with `DictationOutcomeCode(rawValue:)` (`LocalStore+Dictations.swift` lines 164 and 759 [H]), so an older build reads the new value as no outcome rather than failing; the exhaustive switches in `DictationsModel.outcome` (line 599) and `DictationsViewState` (lines 497 and 652) must gain the case;
  - **the hub reads it:** a `heldSecure` row shows "Password field · 14:02", with no preview and no Paste or Copy;
  - **rows stored as `.held` before this change are treated as possibly secure:** no preview and no buttons in the hub (time and "Not inserted" only). A row body click still opens Dictations, which is the user's own window;
  - Q11 (do not keep these words in history at all) remains the cleaner fix, and this design recommends it to the owner (8.3).
- **Say what happened to the words (second audit, finding 8).** Within the menu line's 120 s window, the meta row of S10 and S11 starts with the outcome for every non-inserted P1, so the dial never shows a failed dictation as an ordinary one. Widths at SF 11 [H, 2026-12-07], all inside 296:

  | P1 | Meta row | Width (pt) |
  |---|---|---|
  | D1, D3, D4, D5 (copied instead) | "Copied, not typed · Figma · 14:02"; worst case with "Microsoft Word" | 174.3; 223.3 |
  | D2 (saved, no text field) | "Saved to Dictations · 14:02" | 140.9 |
  | D6, D7, D8 (not inserted) | "Not inserted · 14:02" | 103.9 |
  | D9 (password field) | "Not typed into a password field" (S11, no words) | |
  | D10, D11 (not transcribed) | "Not transcribed · 14:02" (S11, no words) | 121.0 |

  After 120 s the meta row returns to "destination · time". Every string joins the copy-fit test (5.2) at SF 11 against 296.
- **Never after the user deletes them.** `IslandHost` (through `RecentDictationsCache`) observes `DictationHistoryChange`. On `.removed(id)` where id is `LastTranscript.sessionID`, the dial falls back to S11 at once, and the shelf cache drops that row. On `.reloaded` (Delete All, or a retention sweep), the cache is rebuilt and, if `LastTranscript.sessionID` is no longer in the store, the dial falls back to S11. That check is one store read on the history event, never on the hover or hotkey path. Today `DictationsModel.delete(id:)` and `deleteAll()` post these events but never touch `LastTranscript` [H, `App/Dictations/DictationsModel.swift` lines 398 to 436]. **Recommended controller change:** drop `LastTranscript` at the same point, so the status menu's Paste Last and Copy Last agree with the Privacy pane and the Delete confirmations.

```
              |                        |                        |                        |                        |
  0 ....................#################HHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHH#################s......ssssss......s
  8 ....................###########{mk}##HHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHH##62%~~~#########s......ssssss......s
 16 ....................#################HHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHH#################s......ssssss......s
 24 ....................#################HHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHH#################s......ssssss......s
 32                     ################################################################################
 40                     ################################################################################
 48                     ###[ Start  ]##[ ins ]#[ cpy ]#[ und ]###[tray ]#[ mic ]##############[ ... ]###
 56                     ################################################################################
 64                     ################################################################################
 72                     ################################################################################
 80                     ###Slack · 14:02~~~~############################################################
 88                     ################################################################################
 96                     ###Let's move the review to Thursday and loop in~~~~~~~~~~~~~~~~~~~~~~~~~~~~~###
104                     ################################################################################
112                     ###Priya on the pricing draft.~~~~~~~~~~~~~~~###################################
120                     ################################################################################
128                     ################################################################################
136                     ################################################################################
144                     ###[{hm}  on this Mac · Parakeet Ultra · 0.38 s]~~~~~~~~~~~~~~~~~~~~~~~~~#######
152                     ################################################################################
160                     ################################################################################
168                        ##########################################################################
```

Body, top to bottom (138 pt below T):

| Element | Height (pt) | Content and style |
|---|---|---|
| Top inset | 8 | |
| **Controls row** | 28 | section 4. It comes first because the pointer arrives from the notch, so it is the nearest row. It stays at T + 8 in every layout, so a swap never puts a different button under a resting pointer |
| Gap | 8 | |
| Meta row | 16 | the destination and time ("Slack · 14:02", SF 11, ink-2-dark), prefixed with the outcome for a non-inserted P1 within 120 s ("Copied, not typed · Figma · 14:02", S10 rules); once ever, the presenting hint instead (5.4); replaced by the **hover caption** while a tool is hovered (S10h) |
| Gap | 2 | |
| Text | 36 | the last dictation, two lines, SF 13/18, ink-dark, tail-truncated. These are the user's words, so SF Pro, not New York. No "Last dictation" title (v1 F8) |
| Gap | 8 | |
| Hallmark | 20 | the one provenance stamp, the real `HallmarkView` cartouche: `sunken-dark` fill, 2 pt chamfer, 1 pt deboss, 6 pt side padding, the 14 pt mark, an 8 pt gap, then `on this Mac · Parakeet Ultra · 0.38 s` in gold-ink-dark Martian Mono 11 at **wdth 75** (O10). Measured [H]: 278.2 pt, and 291.4 pt in the worst case ("Parakeet TDT v2 · 12.40 s"), inside the 296 content width |
| Bottom inset | 12 | |

Hallmark notes:

- The cleanup model (`S1-mini` or `rules`) is not in the visible line. With it, the line is 336.1 pt of text at wdth 87.5 and cannot fit.
  - It goes in the hallmark's help tag and VoiceOver label (the full line "on this Mac · Parakeet Ultra · S1-mini · 0.38 s") and in Dictations' fineness line.
  - DESIGN.md already sends "facts beyond two" to the hover.
  - The visible Undo AI Edit button already says that cleanup changed the words.
- The engine is the real one (the `StatusItemController` engine line), never v1's hard-coded "Parakeet" (`IslandHost.hallmarkText()`, lines 566 to 569 [H]).
- A unit test measures the longest engine name with a five-character figure against 296.

**S10h Dial with the hover caption.** The pointer rests on Paste. The caption replaces the meta row's text at once, naming the frontmost app and the bound chord.

```
              |                        |                        |                        |                        |
  0 ....................#################HHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHH#################s......ssssss......s
  8 ....................###########{mk}##HHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHH#################s......ssssss......s
 16 ....................#################HHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHH#################s......ssssss......s
 24 ....................#################HHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHH#################s......ssssss......s
 32                     ################################################################################
 40                     ################################################################################
 48                     ###[ Start  ]##[ ins ]#[ cpy ]#[ und ]###[tray ]#[ mic ]##############[ ... ]###
 56                     ################################################################################
 64                     ################################################################################
 72                     ################################################################################
 80                     ###Paste into Safari~~~~##⌃⌘V###################################################
 88                     ################################################################################
 96                     ###Let's move the review to Thursday and loop in~~~~~~~~~~~~~~~~~~~~~~~~~~~~~###
104                     ################################################################################
112                     ###Priya on the pricing draft.~~~~~~~~~~~~~~~###################################
120                     ################################################################################
128                     ################################################################################
136                     ################################################################################
144                     ###[{hm}  on this Mac · Parakeet Ultra · 0.38 s]~~~~~~~~~~~~~~~~~~~~~~~~~#######
152                     ################################################################################
160                     ################################################################################
168                        ##########################################################################
```

- The caption is the tool's label in SF 11 ink-2-dark, an 8 pt gap, then its chord in Martian Mono 11 ink-2-dark when one is bound ("⌃⌘V" is 20.4 pt [H]).
- It returns to the meta text 240 ms after the pointer leaves the row.
- The longest label is "Change the microphone after this dictation" (224.9 pt at SF 11 [H]). With a chord, the longest is "Paste into Microsoft Word ⌃⌘V" (164.2 pt). Both fit 296.

**S11 Short dial at rest** (320 × 106). Used when there is no last dictation, when "Show last dictation in the notch" is off, when a hover opens the dial more than 120 s after the dictation, and for a dictation refused by a password field or deleted (S10 rules). Slots 2 to 4 are filled only when a last dictation exists that may be pasted (not refused, not deleted); otherwise they stay empty and reserved, as sketched.

```
              |                        |                        |                        |                        |
  0 ....................#################HHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHH#################s......ssssss......s
  8 ....................###########{mk}##HHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHH#################s......ssssss......s
 16 ....................#################HHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHH#################s......ssssss......s
 24 ....................#################HHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHH#################s......ssssss......s
 32                     ################################################################################
 40                     ################################################################################
 48                     ###[ Start  ]############################[tray ]#[ mic ]##############[ ... ]###
 56                     ################################################################################
 64                     ################################################################################
 72                     ################################################################################
 80                     ###Hold Fn to dictate~~~~~~#####################################################
 88                     ################################################################################
 96                     ################################################################################
104
```

The meta row reads "Hold Fn to dictate" in ink-2-dark, naming the user's configured key.

**S12 Capturing dial** (320 × 106). Opened by a click on the capture wings or the housing, by a dwell armed by fresh pointer motion (3.5; never by wings growing under a still pointer), or by the shortcut. This one is a toggle or hands-free session.

```
              |                        |                        |                        |                        |
  0 ....................#################HHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHH#################s......ssssss......s
  8 ....................###########{MK}##HHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHH##00:41~~~~~#####s......ssssss......s
 16 ....................#################HHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHH#################s......ssssss......s
 24 ....................#################HHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHH#################s......ssssss......s
 32                     ################################################################################
 40                     ################################################################################
 48                     ###[ Insert ]##[ pau ]###########################( mic )######[  x  ]#[ ... ]###
 56                     ################################################################################
 64                     ################################################################################
 72                     ################################################################################
 80                     ###Listening · into Slack~~~~~##################################################
 88                     ################################################################################
 96                     ################################################################################
104
```

- The meta row carries the state word and the destination: "Listening · into Slack", "Listening · no text field, saving to Dictations" (229.8 pt [H]), "Dictation paused", "Writing". The mark above carries the state, and the word is for Differentiate Without Color.
- The live mark keeps running in the band. **No live words:** streaming partials are not built, and they would put transcript text at the top of a screen others can see.
- Microphone is shown disabled, labelled "Change the microphone after this dictation".
- Push-to-talk hold: the primary slot stays empty but reserved (key release is the stop), with no Pause. Cancel and More are present.
- Writing: the primary slot is empty and Cancel becomes "Don't insert". The machine's `cancelKeepingTranscript` keeps the words for Paste Last.

**S13 Hub** (320 × 264, n = 3). Present only when "Show recent dictations in the notch" is on (default off, O8). Opened by a click on Recent (slot 5), or by "Show Halo Controls" pressed while the dial is pinned. **Never on hover, never from a notice, and not by scrolling.** The sketch shows the first row hovered.

```
              |                        |                        |                        |                        |
  0 ....................#################HHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHH#################s......ssssss......s
  8 ....................###########{mk}##HHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHH#################s......ssssss......s
 16 ....................#################HHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHH#################s......ssssss......s
 24 ....................#################HHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHHH#################s......ssssss......s
 32                     ################################################################################
 40                     ################################################################################
 48                     ###[ Start  ]##[ ins ]#[ cpy ]#[ und ]###[=rec=]#[ mic ]##############[ ... ]###
 56                     ################################################################################
 64                     ################################################################################
 72                     ################################################################################
 80                     ###Slack · 14:02~~~~############################################################
 88                     ################################################################################
 96                     ###Let's move the review to Thursday and loop in~~~~~~~~~~~~~~~~~~~~~~~~~~~~~###
104                     ################################################################################
112                     ###Priya on the pricing draft.~~~~~~~~~~~~~~~###################################
120                     ################################################################################
128                     ################################################################################
136                     ################################################################################
144                     ###[{hm}  on this Mac · Parakeet Ultra · 0.38 s]~~~~~~~~~~~~~~~~~~~~~~~~~#######
152                     ################################################################################
160                     ################################################################################
168                     ################################################################################
176                     ###13:41~~~~##Ship notes for the 1.2 build~~~~~~~~~~~~~~~~~~~~#[ins] [cpy]######
184                     ################################################################################
192                     ################################################################################
200                     ################################################################################
208                     ###11:07~~~~##Can you send the deck to Mara~~~~~~~~~~~~~~~~~~~##################
216                     ################################################################################
224                     ################################################################################
232                     ###09:52~~~~##Remind me to call the dentist~~~~~~~~~~~~~~~~~~~##################
240                     ################################################################################
248                     ################################################################################
256                      ##############################################################################
264
```

- **Rows.** The shelf lists the three dictations before the last one, newest first. Each row is 28 pt: the time in Martian Mono 11 ink-2 (40 pt), an 8 pt gap, then the preview in SF 13 ink-dark, one line, tail-truncated.
  - **Password-field and legacy held rows.** The hub reads the stored outcome (S10 rules). A `heldSecure` row reads "Password field · 14:02" (115.2 pt at SF 11 [H]); a row stored as `.held` before this change reads "Not inserted · 14:02". Neither shows a preview, and neither gets row hover buttons.
  - With "Show last dictation in the notch" off, the preview becomes the app and length ("Slack · 0:12", ink-2), from `DictationSummary.appName` and `audioMilliseconds`.
- **Row hover.** The row fills `sidebar-selection-dark`, and two 24 pt buttons (radius 6) appear at the trailing end: Paste (`text.insert`) and Copy (`doc.on.doc`).
  - **Shelf Paste ships only after an independent review** of its new insertion-path entry (7.3 step 13). Until then the row offers Copy and open-in-Dictations only.
- **Row click.** A click on the row body opens that dictation in Dictations (`openRecovered(id)`'s path, generalised to any id; it activates Halo).
- **No store reads on the hover or hotkey path.** A four-item cache from `dictationSummaries(before: nil, limit: 4)` (`LocalStore+Dictations.swift` line 104 [H]) is refreshed on history change events.
- **Pressed state.** Recent shows `control-pressed-dark` while the hub is open. A second click on it returns to the dial.

**S14 Pinned dial.** This is S10, S11, S12 or S13 opened by "Show Halo Controls".

- It stays open until one of these happens: the shortcut again (from the dial it toggles the hub; from the hub it closes), a click outside, or Esc. Esc in the hub returns to the dial, and Esc in the dial closes it.
- Esc is consumed by an event tap that exists only while the dial is pinned (v1 D16). With O7 adopted, the arrows and Return are consumed too (4.7).
- **The consuming tap needs a grant Halo may not hold** (4.7 lists it per regime). Without it, the pinned dial still opens, consumes no keys, and its meta row reads "Allow typing to use the keyboard here" with the Privacy action (`arrow.up.forward.app`, opening the regime's typing list). Esc and the arrows then reach the frontmost app and do nothing in Halo. The shortcut pressed again, or a click outside, closes the dial.
- Pointer exit does not close it.

**S15 Hidden.** Nothing is drawn and the sensor is off. The status item keeps its capture dot; when the status item is itself behind the housing, the visible fallback indicator applies instead (2.7, O16). The last frame before hiding is the "Halo is hidden" notice (C1, section 5).

### 3.4 Transitions, springs and timing

Every spring has bounce 0, so nothing overshoots (DESIGN.md Motion: "Springs have no overshoot"). Times come from the analytic solver that `IslandMovement` uses (stiffness = (2π/duration)², damping ratio 1 − bounce): 95 percent and 99.5 percent [H, computed 2026-12-07 in `design-calm.md`].

| Token | Value | 95 / 99.5 % | Used for | Status |
|---|---|---|---|---|
| `detent` | 0.16, bounce 0 | 121 / 189 ms | rest ↔ Aware | existing |
| `morph` | 0.28, bounce 0 | 211 / 331 ms | wings out at the hotkey; compact width changes; a swap that changes size | existing |
| **`unfold`** | **0.32, bounce 0** | **242 / 378 ms** | compact or Aware → any expanded view; dial → hub | **new token** (O1) |
| `retract` | 0.22, bounce 0 | 166 / 260 ms | every collapse; hub → dial; snaps hidden within 1 pt of the housing | existing |
| `lead` | 60 ms | | content after the hull starts | existing |
| `quick` | 140 ms, ease-out (0.2, 0, 0, 1), opacity plus a 2 pt rise | | content in; label and caption swaps | existing |
| `contentOut` | 100 ms, opacity only | | content out | existing |
| `stamp`, `hold`, `land` | 90, 240, 180 ms | | Ready | existing |
| `wind` | 120 ms opacity | | every Reduce Motion variant | existing |

About `unfold`:

- It is slower than `settle` (153 / 209 ms) on purpose. A 172 pt drop at `settle` reads as a snap. Opening is unhurried, and closing is faster.
- It uses bounce 0. `design-power.md` proposed bounce 0.10 (0.15 percent overshoot, under a device pixel) with a 60 ms width-then-depth stagger, and one judge preferred it. Two judges kept Touchstone's "no overshoot" literally, and the one-family shape cannot form the trapezoid the stagger was meant to avoid. The owner may still choose power's spring (O1).
- Fallback if the owner declines a new token: reuse `wingsLead` (0.24, bounce 0; 181 / 283 ms).
- Retired tokens: `wingsLead` (no axis stagger), `island.shoulder`, `island.bodyRadiusRest`, and `processingRibbonMarkLight` / `Shadow` (Writing uses the streak).

**Open, from rest, Aware or a compact notice** (an armed dwell, a click, the shortcut, or an arriving P0 or P1; a P2 or P3 opens only by dwell, click or shortcut):

| t (ms) | Event |
|---|---|
| 0 | the hull springs on `unfold` from its current shape (w, d, e, r) to the target, all four at once, from the current position and velocity (`IslandMovement.retarget`, which v1 never called, `motion.md` F4) |
| 60 | group 1, the controls row (or the notice's text and buttons), runs `quick` |
| 100 | group 2, the meta row, text and hallmark, runs `quick`; no per-button stagger |
| 242 | the hull is at 95 percent; the body takes clicks from here, and never sooner than 300 ms after the last layout swap (`BodyClickGate`, kept) |
| 378 | settled; the static shadow fades in over `quick` |

**Close** (exit grace passed, a click outside, a click on the band, a notice timing out):

| t (ms) | Event |
|---|---|
| 0 | content runs `contentOut`; the body stops taking clicks |
| 40 | the hull springs on `retract` to the next shape: the compact capture shape if a dictation is live, a compact notice if one is queued at rest, otherwise rest |
| about 300 | gone (99.5 percent at 40 + 260) |

**Dial and hub.**

| From → to | Trigger | Shape | Content | Clicks |
|---|---|---|---|---|
| Dial → hub | click Recent; the shortcut while pinned | d on `unfold`, 172 → 264; width constant | the shelf rows run `quick` as one group at +60; everything above stays put | rows from +300 |
| Hub → dial | click Recent; Esc while pinned | shelf `contentOut` at 0; d on `retract` at +40 | | |
| Hub or dial → rest | exit grace; click outside; click on the band | as Close | | off at 0 |

**Swaps in place.** Rest dial to capturing dial (the hotkey while the pointer is inside), dial to notice, notice to notice, or a click on the status figure:

- Content runs `contentOut`, then the new content runs `quick`.
- The hull retargets on `morph` only if the size changes (172 → 106; a notice wider than 320).
- The controls row keeps its y, so the button under a resting pointer never changes position.
- Clicks are ignored for 300 ms after the swap.

**Hotkey while expanded and the pointer is outside.**

- The leading mark switches to the Warming or Listening rendition in the band in the same transaction: within two display frames, from pre-cut keyframes.
- The body retracts on `retract` from t = 0, and content runs `contentOut`.
- The width settles from 320 to 299 on the same spring.

**From Writing to a P1 notice.**

- The leading streak stops. The mark cross-fades over `quick` to the ink-3 still with its badge. The trailing timer cross-fades to the outcome glyph.
- The body unfolds at t = 60 ms.
- When the notice's life ends, the body retracts on `retract`, and the 56 pt wings follow on `retract` to rest.

Every transition starts from the current analytic state, never from the last target. So a hover exit mid-open, or a hotkey mid-close, bends smoothly (WWDC23 10158 on velocity when a spring is retargeted, via `motion.md`) [M]. The hotkey preempts any transition in the same frame. Keyframes are sampled once per transition (v1 measured 0.095 ms for 70 paths).

### 3.5 Hover intent and hover reactions

The thresholds are the existing `HoverGate` values in `tokens.json` `island.gate` [H]. They agree with outside sources: boring.notch's default dwell is 0.3 s, and hoverIntent's rule is "open when the pointer slows" (`motion.md` 4.2) [M].

| Rule | Value |
|---|---|
| Sweep filter | a pointer moving along the bar never wakes the notch: within 50 ms, \|vx\| > 2\|vy\| and speed > 150 pt/s blocks Aware |
| Aware | 40 ms in the sensor below 300 pt/s (EMA), or 120 ms continuously |
| **Arming (new)** | Aware, the dwell and the rest commit are **armed only by a pointer-motion event inside the sensor or a Halo target (not a covered band, 2.3) that arrives after the latest shape or state change**. The event-free hit-test re-runs of 2.6 never arm anything. Time spent by a still pointer never counts. Any close or change not caused by the pointer (Esc, the shortcut, the hotkey, a notice timing out, Ready landing, capture wings appearing) **disarms** the gate until the pointer leaves the keep zone and comes back. A parked pointer at the top centre therefore never opens anything, however long it stays |
| Dial | an armed 300 ms dwell in the sensor or any shape; **or** a rest commit (< 30 pt/s for 100 ms, at least 80 ms after Aware), which lets a deliberate reach open in about 200 ms; **or** a click |
| Hub | **never on hover.** A click on Recent, or the shortcut while pinned |
| Compact capture or compact notice under the pointer | the **compact hover acknowledgement** (below) instead of Aware, because the wings are already out. An armed 300 ms dwell or a click opens S12, or the notice's S9 (never the dial) |
| Menu guard | no Aware or open while a pop-up menu (level 101) is on screen or any button is down, until the pointer drops below H + 24 once. A tab drag through the notch never opens it |
| Exit | from Aware, 100 ms. From an expanded view, 240 ms after the pointer leaves the keep zone (path bounds + 10 pt). Top-edge retention: a pointer within 1.5 pt of the screen top is held, and closing needs two outside samples 80 ms apart |
| Cooldown | 400 ms after a pointer-driven close; a click still opens |
| Click-only | in a full-screen app, when full-screen state is unknown, with an auto-hiding menu bar, or with Settings "Open the notch: On click". Aware still shows, so the notch still acknowledges the pointer |
| Never | close while a button is pressed; open on hover during a drag; a haptic during capture |
| Notice countdown | hover pauses it; on exit it resumes with at least 1 s left |

Acceptance (v1 spike 5): 0 false dial opens, at most 1 false Aware per 10 minutes, every deliberate reach Aware within 120 ms, the hub never on hover, and no open of any kind under a stationary pointer (7.3 step 7).

**Hover reactions, within Touchstone.**

- **Aware (S1).** The notch visibly leans out 10 pt per side. It is the only reaction at rest. While a P2 is unresolved, Aware is that notice's compact form instead (5.1).
- **Compact hover acknowledgement (new; the owner asked for shapes that "react to hover").** It runs when an armed pointer enters the housing or the free part of a compact capture or notice wing (with both gaps unknown, the designed default, that is the housing only, 2.3). The first draft deepened the shape 2 pt with no width change, which is exactly the motion the design rejects for v1 ("v1's peek was invisible", S1); it was 0 pt with M = 0, a bare 2 pt step for capture, and 1 pt under Reduce Motion (second audit, finding 6). Now:
  - **notice:** the 40 pt wings lean out 6 pt per side on `detent`, as Aware leans, and the shape deepens from H to T; the extra 6 pt is drawn on both sides for symmetry and, like any covered band, is click-through wherever the gap is smaller (2.3). The trailing reading cross-fades over `quick` to `chevron.down` (13 pt, ink-2-dark), which says "this opens";
  - **capture:** the width never changes while you speak (DESIGN.md bar rule), so the shape deepens to T + 6 (40 pt here; 6 pt, 12 device px, below the menu bar's lower edge) on `detent`, and the trailing reading (timer or destination glyph, which is live state and stays) lifts from ink-2-dark to ink-dark over `quick`;
  - **when T = H** (auto-hide or full screen, M = 0), the notice's depth step is 0, so both forms also draw the 1 pt `border-dark` lower edge from the Reduce Motion form (`border-hc-dark` under Increase Contrast);
  - on exit it reverses after 100 ms, on `detent`;
  - no glow, scale, colour change of the hull, or overshoot; nothing gold changes. It is the compact twin of Aware, so the notch answers the pointer in every state, not only at rest;
  - the sizes (+6 per side, T + 6) are a tunable recorded with O11 as O15, and 7.3 step 3 has a visibility pass for them.
- **Icon buttons.** On hover, the glyph goes from ink-2-dark to ink-dark and the 28 pt well from `sunken-dark` `#202522` to `sidebar-selection-dark` `#323734`, over `quick`. The primary goes to `graphite-hover-dark`. Press: `control-pressed-dark` (primary `graphite-pressed-dark`) at once. No scale, no glow, never gold. Hover comes from the panel's tracking area, not `onHover` (v1 rule).
- **The hover caption (S10h).** The button's name and chord replace the meta row's text at once.
- **Shelf rows (S13).** The row fills and its two buttons appear over `quick`.
- **Haptic.** One haptic, only when a hover commits to the dial: `NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .drawCompleted)`, at most one per 0.5 s.
  - It never fires on Aware, on a click, for a notice, or during capture (the actuator is audible to the microphones).
  - This keeps v1 owner decision 10. Section 7.3 tests `.alignment` against it with an A/B (O12).

---

## 4. Tools (icon controls)

### 4.1 Rules

1. **Icons only.**
   - Icon buttons are 28 × 28, with a 13 pt semibold SF Symbol and radius 8 (the bar's `iconButton`), glyph ink-2-dark on a `sunken-dark` well.
   - The one primary is 40 × 28 on `graphite-dark` with an `on-graphite` glyph.
   - Help tag = VoiceOver label = hover caption text. The caption also shows the bound chord.
   - Disabled: glyph ink-3, no hover fill, and the reason as its label.
   - Increase Contrast: a 1 pt `border-hc-dark` stroke on every button.
   - Copy feedback: the glyph cross-fades to `checkmark` for 1 s, and the caption says "Copied".
2. **Fixed slots.** Eight slots, in four groups: `[1 primary] · [2 3 4: the last dictation] · [5 6: Halo] · [7 second thought, 8 More]`. A slot that does not apply stays empty and reserved, so nothing shifts under the pointer.
3. **The primary slot is slot 1 in every layout.** It is Start at rest and Insert while capturing. A start, then a click on the same spot, means "start, then finish", never "start, then cancel".
4. **The trailing pair is fixed.** More is always slot 8. Slot 7 is the "second thought" slot in every layout: Cancel while capturing, Don't insert while writing, a notice's action. It is empty at rest.
5. **Show only what works now.**
   - A control that would do nothing is absent: no Pause in push-to-talk, no Undo AI Edit when cleanup changed nothing, no Record a meeting (not built).
   - A control that is temporarily blocked is disabled, with the reason as its label: Start while the model downloads, Microphone while capturing.
6. **Settings are not tools.** Listening mode, Show Halo in, and the Hide durations change behaviour beyond this moment, so they live in More with a checkmark on the current value. v1's one-click mode flip and immediate hide go.
7. **Every tool also lives in the status item menu**, and every tool has an assignable global shortcut slot. When the status item is hidden behind the housing (2.7), the notch's More and Control-click carry that whole menu, so parity holds from the notch.

### 4.2 Slots per layout

| Layout | 1 | 2 | 3 | 4 | 5 | 6 | 7 | 8 |
|---|---|---|---|---|---|---|---|---|
| Rest, with a last dictation | Start | Paste | Copy | history on: Undo AI Edit; history off: Paste as Spoken (either only when cleanup changed the words) | Dictations, or Recent when the shelf is on | Microphone | | More |
| Rest, last dictation refused by a password field or deleted | Start | | | | Dictations or Recent | Microphone | | More |
| Rest, no last dictation | Start | | | | Dictations (or Recent, if history has items) | Microphone | | More |
| Capturing, toggle or hands-free | Insert | Pause / Resume | | | | Microphone (disabled) | Cancel | More |
| Capturing, push-to-talk | (reserved) | | | | | Microphone (disabled) | Cancel | More |
| Writing | (reserved) | | | | | Microphone (disabled) | Don't insert | More |
| Notice | | | | | | | the notice's action | Close |

Slot x positions from the content's left edge (content width 296):

| Slot | 1 | 2 | 3 | 4 | 5 | 6 | 7 | 8 |
|---|---|---|---|---|---|---|---|---|
| x (pt) | 0 to 40 | 48 | 80 | 112 | 152 | 184 | 236 | 268 to 296 |

The gaps are 8 after the primary, 4 within a group, and 12 between groups 2 and 3. Groups 1 to 3 use 212 pt from the left. The trailing pair uses 60 pt from the right. That leaves 24 pt of air. Space alone separates the groups, with no visible rule (Touchstone: rows inside a panel are rule-separated, not boxed).

### 4.3 Inventory

The backends are the status item's `actions` (`App/StatusItemController.swift` lines 256 to 270 [H]) unless a row says otherwise.

| id | SF Symbol (non-nil on 26.1 [H]) | Label (help, VoiceOver, caption) | Chord in the caption | Shown when | Focus | Backend |
|---|---|---|---|---|---|---|
| `start` | `mic.fill` on graphite | "Start dictation" (hint "Or hold Fn", the user's key) | the Toggle chord if bound; otherwise the dictation key, "Fn" | engine ready | the frontmost app keeps focus | `actions.start()` |
| `start` (blocked) | `mic.fill`, disabled | "Start dictation: model downloading" (183.4 pt) / "Start dictation: speech model isn't ready" (213.0 pt) | | model missing, downloading or failed | | `ResourceCoordinator.readiness` |
| `insert` | `checkmark` on graphite | "Insert now" (the status menu's string) | the Toggle chord | toggle or hands-free, listening or paused | | `actions.insertNow()` |
| `pause` | `pause.fill` / `play.fill` | "Pause dictation" / "Resume dictation" | ⌃⇧Space (shipped default) | toggle or hands-free only | | `actions.togglePause()` |
| `cancel` | `xmark` | "Cancel dictation"; while Writing, "Don't insert" | Esc (the dictation's own handling) | listening, paused, writing | | `actions.cancelDictation()`; after `minimumHold` the words stay for Paste Last (`cancelKeepingTranscript`) |
| `paste` | `text.insert` | "Paste into Safari" (the frontmost app, middle-truncated at 90 pt; "Paste last dictation" when it is unknown); Option: "Paste as spoken" | ⌃⌘V (shipped default) | a last dictation exists **that was not refused by a password field and not deleted** (3.3 S10 rules) | acts on the frontmost app | `actions.pasteLast()` / `pasteLastAsSpoken()` |
| `copy` | `doc.on.doc` → `checkmark` for 1 s | "Copy last dictation", then "Copied"; Option: "Copy as spoken" | ⌃⌘C (shipped default) | as `paste` | none | `actions.copyLast()` / `copyLastAsSpoken()` |
| `undoAIEdit` | `arrow.uturn.backward` / `arrow.uturn.forward` | "Undo AI Edit" / "Redo AI Edit" | new slot, unbound | cleaned text differs from raw, history is on, and as `paste` | none | **needs wiring**: `DictationsModel.toggleAIEdit(id:)` (line 439 [H]) with `LastTranscript.sessionID`. It swaps the last dictation to the raw words, so Paste and Copy use them. It never edits text already inserted in another app, and the label never claims it does |
| `pasteSpoken` (slot 4 when history is off) | `text.quote` (non-nil on 26.1 [H]; recognition checked in step 12) | "Paste as spoken into Safari"; Option: "Copy as spoken" | the existing alternates' slots, unbound | history is off, `LastTranscript.rawText` differs from `text`, and as `paste` | acts on the frontmost app | `actions.pasteLastAsSpoken()` / `copyLastAsSpoken()`, which already read `LastTranscript.rawText` in memory (`StatusItemController.swift` line 125 [H]). Today these exist only as Option alternates in the status menu (lines 148 to 151, `isAlternate`), which no icon can reveal |
| `language` (More and status menu) | | "Language" ▸, one row per language, a checkmark on the current value; the Settings strings and grouping (full, then Beta) | new slot "Next Dictation Language" (switches between the last two languages chosen [L]), unbound | always | none | the Settings picker's value (`DictationSettingsView.swift` line 97, `S.languageTitle` "Language" [H]); applies from the next dictation, never mid-utterance |
| `cleanup` (More and status menu) | | "Clean up dictation" (checkmark toggle, the Settings string `enabledTitle`) | new slot, unbound | always | none | `CleanupSettings.enabled` (`cleanup.enabled`, default on [H]); applies from the next dictation |
| `dictations` | `tray.full` | "Open Dictations" (opens on the last dictation) | new slot, unbound | history on, shelf off | activates Halo | the main window's Dictations section |
| `recent` | `rectangle.stack` | "Show recent dictations" / "Hide recent dictations" | "Show Halo Controls" twice | shelf setting on and history has items; n ≥ 1 | none | opens S13; when n = 0 it is `dictations` instead |
| `microphone` | `mic.and.signal.meter` | "Microphone: MacBook Pro Microphone" (the current device; 203.1 pt); disabled: "Change the microphone after this dictation" | | always | none (a menu; spike 8.4) | `NSMenu` from `InputDevice` plus Automatic, writing the Settings picker's value |
| `more` | `ellipsis` | "More" | | always | none (a menu; spike 8.4) | 4.6 |
| shelf `copy` | `doc.on.doc`, 24 pt | "Copy dictation from 13:41" | | row hovered | none | the pasteboard write `DictationsModel` uses |
| shelf `paste` | `text.insert`, 24 pt | "Paste dictation from 13:41 into Safari" (243.3 pt with "Microsoft Word") | | row hovered, **after the review gate** | acts on the frontmost app | **new**: an insertion-path entry that pastes a given dictation's shown text (raw when its AI edit is undone) through the same planner as Paste Last, which refuses secure fields |
| shelf row | | "Dictation from 13:41 in Slack" (plus the words when the text setting is on) | | | activates Halo | `openRecovered(id)`'s path, generalised |
| status figure | its glyph | the pending notice's title, or "Parakeet Ultra 62% downloaded" | | 4.5 | none | shows that notice (a swap) |

Removed from v1's dial: `record` (wired to `break`; meetings are not built), `mode` (a silent hold or tap flip) and the top-level `hide` (always "until next launch"). Mode and Hide move into More with their real choices.

**Glyph choices.**

- **`tray.full` for Dictations,** here and in every notice that opens Dictations. The "saved" reading is `tray.and.arrow.down`, so the tray means "your words went there".
- **`rectangle.stack` for Recent,** used only for the shelf toggle, and only if the glyph check passes (7.3 step 12).
- **`checkmark` and `xmark` for Insert and Cancel.** v1 fix 10 found that `stop.fill` read as Discard.
- **`mic.and.signal.meter` for Microphone** sits two groups away from Start's `mic.fill`. Its meter bars tell them apart. The glyph check confirms this (Q10).
- Never `waveform`. Never the mark as a button: the mark is a state, not a control.

### 4.4 Row widths (content width 296)

| Layout | Row | Fits |
|---|---|---|
| Rest, full | `[Start 40] 8 [Paste] 4 [Copy] 4 [Undo] 12 [Dictations] 4 [Microphone] … [ ] 4 [More]` | 212 from the left plus 60 from the right; 24 pt of air |
| Capture, toggle or hands-free | `[Insert] 8 [Pause] … [Microphone, disabled] … [Cancel] 4 [More]` | yes |
| Capture, push-to-talk | `[ reserved ] … [Microphone, disabled] … [Cancel] 4 [More]` | yes |
| Writing | `[ reserved ] … [Microphone, disabled] … [Don't insert] 4 [More]` | yes |
| Notice | text … `[Action] 4 [Close]` | 4.2 |

A slot-table unit test checks every layout: every control has a symbol and a label, no slot holds a no-op action, push-to-talk shows no Pause, and every slot keeps its x.

### 4.5 The status figure (right band of an open dial or hub)

- **What it shows.** At most one item, in priority order:
  1. an unresolved P2: its role badge glyph in its role tint;
  2. an unseen P1 within the menu line's 120 s window (second audit, finding 8): its role badge glyph. "Unseen" means its expanded life ended, or the hotkey dropped it (5.3 rule 1), without the user hovering it, clicking it or opening it in a Halo window;
  3. a model download: `62%` in Martian Mono 11 ink-2 (21.5 pt [H]), updated at most once a second, and only while the dial or hub is open.
- **Placement.** It starts 6 pt right of the housing, inside the 49.5 pt band.
- **Click.** A click shows that notice (a swap in place). It is the only clickable thing in the band. Elsewhere, a band click closes the dial (2.6).
- **Why.** This is how P2 notices, and a P1 the user missed, stay reachable after they close, without a custom badge (Apple HIG Notifications, via `halo-notifications.md`) [M].
- **Without the figure,** the right band is empty, and the left band holds the idle mark.

### 4.6 Overflow: More (and Control-click on the notch)

`NSMenu.popUp(positioning:at:in:)` from the panel, anchored under the More button:

```
Language ▸             ✓ English / … (full languages), then Beta
Clean Up Dictation                        (checkmark toggle; the existing setting)
Paste as Spoken                           (shown when a last dictation can be pasted and cleanup changed it)
Copy as Spoken
──────────
Listening Mode ▸       ✓ Hold to talk, double-tap to lock
                         Tap to start, tap again to stop
Show Halo In ▸         ✓ Automatic / Notch / Floating Bar
Show Last Dictation in the Notch          (checkmark toggle; the existing setting)
Show Recent Dictations in the Notch       (checkmark toggle; the one-time path to the hub, O8; disabled with history off)
──────────
Hide While Presenting                     (checkmark toggle for the manual mode, with its bound shortcut shown; off at launch)
Hide Halo ▸            For 1 Hour / Until Halo Relaunches
──────────
Open Dictations
Open Halo
Settings…
```

- Menu rows reuse the Settings strings, so the notch and Settings never disagree.
- **Language and Cleanup are the per-moment controls Halo already has** that v1 and the first v2 draft left in Settings. Language matters most to bilingual users, who switch it between dictations. Both apply from the next dictation.
- **Language is not a fixed slot.** A ninth 28 pt slot needs 32 pt (with its 4 pt gap), and the row has 24 pt of air (4.2). It is the first row of More instead, so it is two clicks away from any app. If the step 12 glyph check or use shows Microphone is rarely changed, slot 6 can become a combined "Input" menu (microphone, then language) without moving any other slot.
- **Paste and Copy as Spoken are visible rows** here, not only Option alternates, because an icon row cannot reveal an Option alternate.
- **Open Dictations is always here,** because slot 5 becomes Recent when the shelf is on.
- **A secondary click** anywhere on the black, or on the housing at rest, pops up the **status item's menu** at the notch. Every tool is then one keyboard-navigable menu away, with no new code paths.
- **When Halo's status item is hidden behind the housing** (2.7), More appends the rest of the status menu after its own rows (the attention and notice lines, Settings…, Quit Halo), so Settings and Quit stay reachable.
- **If the spike fails.** If v1 task 8.4's spike shows that `NSMenu.popUp` from a non-activating panel takes focus on 26.1:
  - More becomes a second icon row inside the dial, and Microphone becomes an in-notch list in the shelf area;
  - the change records it.

### 4.7 Keyboard and parity

**"Show Halo Controls"** is a new status menu item and global shortcut.

- It opens S14 pinned. Pressed again while pinned, it toggles the hub (when the shelf is on), then closes.
- Its default chord is chosen with `DictationShortcuts.refusal` against the system and Halo tables (⌃⇧Space, ⌃⌘V, ⌃⌘C and Fn are taken). The owner picks from the collision-checked candidates (O5).

**Pinned keys (O7).** v1 D16 already installs a consuming `CGEventTap` for Esc, only while the dial is pinned. This design proposes extending the consumed set, while pinned, to Esc, ←, →, ↑, ↓ and Return:

- The arrows move a 2 pt `border-hc-dark` focus ring (never gold) across the tool row's enabled slots and, in the hub, down into the shelf rows.
- Return activates the focused control.
- Every other key passes through to the frontmost app and unpins (closes) the dial. The panel never becomes key.
- No digit keys.
- This ships only after v1 tasks 8.4 (pop-up focus) and 8.5 (the event tap) pass on 26.1. If the owner declines, only Esc is consumed, as in v1.

**The grant the consuming tap needs, and the fallback.** A tap that drops events (`CGEvent.tapCreate` with `.defaultTap`) needs more than the listen-only `KeyEventTap` Halo runs for Fn today (`Hotkeys/KeyEventTap.swift`, `.listenOnly` [H]). v1 D16 assumed Accessibility, "which Halo already holds for insertion" [M, spike]. Halo does not always hold it: the user can skip the typing step, and notices H3 and D4 exist for that case. Per regime (`HaloPlatform/PermissionRegime.swift` [H]; the grant per regime is [M] until task 8.5 checks it on each):

| Regime (`PermissionRegime`) | macOS | Grant the consuming tap needs (to confirm in 8.5) | Halo's check |
|---|---|---|---|
| `accessibility` | 26.x | Accessibility | the typing scope Halo already reads (`ControlPermission`) |
| `deviceControl` | 27.0 to 27.2 | Device Control and Data Access | the same scope check |
| `protectionOverride` | 27.3 and later | Input Monitoring, then System & App Protection Override | both checks |

- Before pinning, Halo checks the grant with the same probe the health monitor uses. It never prompts from the notch.
- **No grant:** no tap is created. The pinned dial opens with no consumed keys, and its meta row reads "Allow typing to use the keyboard here" with `arrow.up.forward.app` "Open Privacy & Security" (the regime's typing list). The arrows, Return and Esc reach the frontmost app and do nothing in Halo. The shortcut pressed again, or a click outside, closes the dial. "Any other key unpins" cannot apply, because Halo sees no keys.
- **Tap creation fails or the tap is disabled** (`tapDisabledByUserInput` or `tapDisabledByTimeout`) while pinned: the same fallback, at once, with the same meta line.
- **Repository rule:** lint guard 10 (`inputSafety`, `Scripts/lint-guards.sh` lines 110 to 115 [H]) rejects `.defaultTap` everywhere today. The OpenSpec change must amend the guard with a one-file exception (for example `App/Island/PinnedKeyTap.swift`) and record why in its `design.md`. Task 8.5 also compares a no-grant alternative: Carbon hot keys registered for Esc, the arrows and Return only while pinned, which consume the key without a privacy grant [L, unverified on 26.1].

**Shortcut slots** (assignable in Settings › Dictation › Shortcuts; unbound unless noted):

- Show Halo Controls (bound, O5).
- **Hide While Presenting (bound, O17).** Its default chord is picked from the same collision-checked candidates as O5 (`DictationShortcuts.refusal` against the system and Halo tables), and must avoid ⌃⌥, which VoiceOver owns (DESIGN.md line 556). An unbound protection that is off at launch and never mentioned protects nobody (second audit, finding 10).
- Undo AI Edit.
- Open Dictations.
- Next Dictation Language and Clean Up Dictation.
- The existing Pause ⌃⇧Space, Paste Last ⌃⌘V and Copy Last ⌃⌘C (`DictationShortcuts.swift` lines 185 to 192 [H]).

**Status menu changes:**

- Add: Undo AI Edit / Redo, Open Dictations, Microphone ▸, Language ▸, Clean Up Dictation, Listening Mode ▸, Show Halo Controls, Hide While Presenting.
- Replace: "Choose how Halo listens" becomes Listening Mode ▸, and "Hide Halo" becomes a submenu.
- Keep "Paste Last Transcript as Spoken" and "Copy Last Transcript as Spoken" as Option alternates in the status menu (they are visible rows in More).
- Remove: "Record a meeting", which is a dead item today (`StatusItemController.swift` [H]) until meetings ship.

A hosted test checks that every dial id has a status menu item with the same label.

### 4.8 Usefulness versus v1

The owner asked for buttons that are "much more useful". This is the concrete delta. "How often" is a judgement [L]; Halo collects no usage data, so the step 12 sessions are the only check.

| Tool | Where in v2 | How often it matters | Against v1 |
|---|---|---|---|
| Start dictation | slot 1, icon | several times a day for pointer users | unchanged action; now an icon with the bound key in the caption, and disabled with a reason while the model downloads |
| Paste last | slot 2 | after a missed insert, a few times a day | unchanged action; names the target app and ⌃⌘V; hidden for password-field and deleted words |
| Copy last | slot 3 | as Paste | unchanged action; "Copied" feedback |
| Undo AI Edit / Redo | slot 4, history on | whenever cleanup changed words the user wanted kept | **new** |
| Paste or Copy as spoken | slot 4 with history off; More | as Undo AI Edit, without history | **moved**: v1 and today only as Option alternates in the status menu |
| Open Dictations | slot 5 | daily for history users | **new** in the notch |
| Recent dictations (hub) | slot 5 when on; More toggle | when an older dictation is needed | **new**, opt-in (O8) |
| Microphone | slot 6 | on a device change, weekly | **new** in the notch (was Settings only) |
| Language | More, first row | per dictation for bilingual users | **moved** from Settings |
| Clean Up Dictation | More | when a user wants raw words for a while | **moved** from Settings |
| Insert now, Pause or Resume | slots 1 and 2 while capturing | every toggle or hands-free session | unchanged actions; icons; Insert is in the slot Start occupied |
| Cancel / Don't insert | slot 7 while capturing or writing | occasionally | Don't insert is **new** (keeps the words for Paste Last) |
| Status figure (a pending P2, a download) | right band | while something needs the user | **new** |
| Listening Mode, Show Halo In | More, with checkmarks | rarely | **changed**: v1 flipped the mode in one click with no visible choice |
| Hide | More: Hide While Presenting (toggle), For 1 Hour, Until Relaunch | per demo or call | **changed**: v1 always hid "until next launch" |
| Record a meeting | none | | **removed**: it did nothing (meetings are not built) |

Net: v1's dial offered six controls, one dead and two that hid real choices. v2 offers up to seven icon slots at rest plus thirteen rows in More, all of them working. Six tools are new to the notch (Undo AI Edit, Dictations, Recent, Microphone, Don't insert, the status figure), and three are moved out of Settings or hidden Option alternates (as spoken, Language, Cleanup).

---

## 5. Halo notifications

### 5.1 The model

One catalog, `HaloNotice`, has two renderers: the notch (S8, S9) and the floating bar's 320 × 56 card. It replaces `IslandFault`-as-notice, `IslandHost.currentNotice` and `FloatingBarNotice`.

```
HaloNotice
  key       coalescing identity: "outcome", "health.microphone", "model.parakeet-ultra", "recovered", "hidden"
  tier      P0 | P1 | P2 | P3
  role      info | warning | error      → the badge on the ink-3 mark and its tint: info.circle.fill,
                                          exclamationmark.triangle.fill, xmark.octagon.fill, each in a
                                          1.5 pt island-hull knockout ring (below)
  trailing  one compact reading: an SF Symbol or a short figure
  title     one line, SF 13 Medium, ink-dark
  detail    optional, one line, SF 12, ink-2-dark
  action    optional: symbol, verb (help = VoiceOver = caption), effect, activates: none | Halo | System Settings
  life      section 5.3
  home      where it stays afterwards
  announce  VoiceOver text and priority
```

A pure, clock-injected `NoticeQueue` in `HaloUI` orders them. `NoticeCenter` in the app feeds it from these sources:

- dictation outcomes;
- `HealthMonitor` diffs, gated by `needsAttention` (`App/Attention.swift`), so the status item and the notch have one source of truth;
- `ResourceCoordinator.readiness` diffs;
- recovery;
- the store opening.

| Tier | Meaning | Presentation | Default life (Standard) | VoiceOver |
|---|---|---|---|---|
| P0 | the key you just pressed cannot work | at once, expanded, even over an open dial or hub; **never while presenting** (5.3 rule 7) | 8 s, or until the next hotkey | high |
| P1 | what happened to the dictation that just ended | at once after Writing, expanded from the capture wings | 4 s for info, 6 s with an action (O2) | high for failures, medium for info |
| P2 | Halo needs something, not caused by this keypress | at rest only, **compact only** (wing 40, the role badge); a hover dwell, a click or the shortcut expands it; then, until resolved, the status figure and Aware's compact form (S1), with one re-post when the user returns (5.3 rule 6) | 6 s compact | medium |
| P3 | background information | at rest only, compact only (wing 40); a hover or click expands it | 4 s | medium, or none if a Halo window already shows it |

**One rule for expanding without intent:** only P0 and P1 do (Summary 4, Principle 3). An earlier draft also unfolded P2 once on its own; the audit found that this contradicted the rule, and that an unasked 320 × 90 body covers status items and the tab strip, which is the owner's original complaint. P2 is still seen: the wing appears with an error or warning badge and its glyph, the status item shows the attention state, and the status figure keeps it one click away.

**An unresolved P2 stays in the notch (second audit, finding 7).** A 6 s compact life is easy to miss, and before this revision the rate limit then kept the notch silent for the rest of the session. H2 is the worst case: the user has a dead Fn key, Halo cannot hear the key to answer with a P0, and the notch was the one place the design said they would learn. So, without drawing anything at rest:

- while a P2 is unresolved, **Aware renders as its 40 pt compact notice** (the badged mark and its trailing glyph), not the empty lean, so the first reach for the notch shows it;
- the compact P2 is **re-posted once when the user returns**: on the first HID input after an idle stretch longer than its life (`CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType:)` with `kCGAnyInputEventType`, polled once a second only while a P2 that was shown during idle waits for the user's return; expected to need no new permission [L, confirm on 26.1]), and on unlock. A show during which the user was idle does not count toward the rate limit; the return show is its counted show (5.3 rule 6).

**The role badge (second audit, finding 13).** In compact P2 and P3 notices the badge is the only role cue, because the title appears only on hover, and Differentiate Without Color relies on it. Against the ink-3 mark it overlaps (`ink-3-dark` `#8c928f`), the dark role tints measure only 1.23:1 (warning `#f7803f`), 1.10:1 (error `#ee7181`) and 1.39:1 (info `#7cb0e5`) with the WCAG relative-luminance formula [H, computed 2026-12-07], so where the badge sits on the mark its outline vanishes for anyone who cannot use hue, and a 9 pt circle and octagon differ by a few corner pixels. So:

- each badge is drawn inside a **1.5 pt `island-hull` knockout ring**, so its edge always sits on black: 8.11:1 (warning), 7.31:1 (error), 9.20:1 (info) [H];
- the badge symbols are **filled SF Symbols whose inner glyphs differ**: `info.circle.fill`, `exclamationmark.triangle.fill`, `xmark.octagon.fill` (all non-nil on 26.1 [H]);
- the badge is 11 pt if the 18 pt mark allows it (with the ring, about 14 pt on an 18 pt mark), otherwise 9 pt with the ring; chosen in the step 1 snapshots and the step 3 photo [L].

### 5.2 Inventory

**Abbreviations.**

- Roles: W = warning, E = error, I = info.
- Lives are the Standard setting.
- Homes: "menu line" is the status item's notice line, kept 120 s. "Attention" is Halo Needs Attention.
- Action effects:
  - "opens Privacy" means `arrow.up.forward.app` "Open Privacy & Security". It activates System Settings at the exact pane, named as the running macOS names it.
  - "opens Models" means `arrow.down.circle` "Open Models in Settings". It activates Halo.

**P0, blockers at the hotkey.** All appear expanded, within two frames of the key. The capture wings turn into the notice wings.

| ID | Trigger | Role | Trailing | Title / detail | Action | Life | Home |
|---|---|---|---|---|---|---|---|
| B1 | hotkey with Microphone not granted (needs the real `microphoneReady` at the hotkey; v1 passed `true`, F7) | E | `mic.slash` | "Halo can't hear you yet." / "Allow the microphone." | opens Privacy | 8 s | Attention |
| B2 | the capture device failed or vanished | E | `mic.slash` | "Microphone unavailable." / "MacBook Pro Microphone stopped." | `mic.and.signal.meter` "Choose a microphone" (menu) | 8 s | menu line |
| B4 | no usable engine (Ultra missing or downloading, no fallback for the language) | W | `62%` or `arrow.down.circle` | "The speech model isn't ready." / "Parakeet Ultra 62% downloaded." or "Not downloaded." | opens Models | 8 s | Settings › Models |
| B5 | the speech service crashed or could not start | E | `arrow.clockwise` | "Speech couldn't start." / "Halo is restarting it." | `arrow.clockwise` "Try again" | 8 s | Diagnostics |

These are not notices:

- B3, a cold model: Warming draws on, and the audio is kept.
- B6, typing not granted: the dictation runs, and D4 explains afterwards. A blocker there would cost the user their words.

**P1, dictation outcomes:**

| ID | Trigger (`DictationFailure` / outcome) | Role | Trailing | Title / detail | Action | Life | Home |
|---|---|---|---|---|---|---|---|
| D1 | `copiedInstead(.couldNotType, app)` | W | `doc.on.clipboard` | "Couldn't type into Figma." / "Copied. Press ⌘V to paste." | `text.insert` "Paste into Figma" | 6 s | menu line, Paste Last |
| D2 | `copiedInstead(.noTextField)`, kept | I | `tray.and.arrow.down` | "No text field." / "Saved to Dictations." | `tray.full` "Open in Dictations", activates Halo | 4 s | Dictations |
| D3 | `copiedInstead(.noTextField)`, not kept (history off, the library closed, or the journal failed) | I | `doc.on.clipboard` | "No text field." / "Copied. Press ⌘V to paste." | none | 4 s | menu line |
| D4 | `copiedInstead(.typingOff)` | W | `doc.on.clipboard` | "Halo can't type yet." / "Copied. Turn on typing to insert." | opens Privacy | 6 s | Attention |
| D5 | `copiedInstead(.appNotAllowed, app)` | W | `doc.on.clipboard` | "Halo can't type into Figma." / **"Copied. Allow it in System Settings."** (changed: the title already names the app; 200.3 pt) | opens Privacy | 6 s | Diagnostics |
| D6 | `notInserted(.focusChanged)` | W | none | "Not inserted." / "You switched apps." | `text.insert` "Paste into the current app" | 6 s | menu line |
| D7 | `notInserted(.pausedTooLong)` | W | none | "Not inserted." / "Paused too long." | `text.insert` | 6 s | menu line |
| D8 | `notInserted(.interrupted)` | I | none | "Not inserted." / "Interrupted by sleep." | `text.insert` | 6 s, once after unlock | menu line |
| D9 | `notInserted(.secureField)` | I | none | "Not typed into a password field." | **none, never Paste** (the planner refuses secure fields) | 4 s | menu line |
| D10 | `transcriptionFailed`, audio kept | E | none | "Couldn't transcribe." / "Audio kept." | `arrow.clockwise` "Retry in Dictations": opens Dictations on the item and starts the retry there. It never inserts later into an app that may have changed | 6 s | Dictations |
| D11 | `transcriptionFailed`, no audio | E | none | "Couldn't transcribe that." | none | 6 s | menu line |
| D12 | `nothingHeard` | I | `mic.slash` | "Halo heard nothing." / "Check the microphone." | `mic.and.signal.meter` "Choose a microphone" | 4 s | none. The bar shows the same card, which ends v1's disagreement (F11) |
| C1 | Hide for 1 hour or until relaunch, chosen in More or the menu | I | `eye.slash` | "Halo is hidden for 1 hour." (or "until Halo relaunches") | `eye` "Show Halo" | 4 s; the last thing drawn before hiding | status menu |

C1 is never drawn for "Hide While Presenting": the screen may already be shared, so Halo hides at once with no farewell frame, and the status menu's checkmark is the confirmation.

These outcomes are not notices:

- Inserted: Ready is the only success signal ("No toast. Success is the text appearing in the field.").
- No input during listening: the trailing `mic.slash` in S4.
- Esc cancel: deliberate.
- Cleanup fell back to rules, or an engine fallback: the hallmark and Dictations say it.
- A download in progress: the status figure and B4 show it.

**P2, needs attention, at rest only:**

| ID | Trigger | Role | Trailing | Title / detail | Action | When | Home |
|---|---|---|---|---|---|---|---|
| H1 | `HealthMonitor`: Microphone no longer granted | E | `mic.slash` | "Halo lost microphone access." / "Dictation can't start." | opens Privacy | once per change; then B1 at each hotkey | Attention |
| H2 | the Fn listener is off where the flow needs it | W | `fn` | "Halo can't hear the Fn key." / "Dictation won't start." | opens Privacy | once per change. This is the only way the user learns, because the key does nothing | Attention |
| H3 | typing scope dropped (and the step was not skipped) | W | `character.cursor.ibeam` | "Halo can't type into apps." / "Dictations will be copied." | opens Privacy | once per change | Attention |
| H4 | a stale grant needs Quit and Reopen | W | `arrow.triangle.2.circlepath` | "Reopen Halo to finish." | `arrow.triangle.2.circlepath` "Quit and reopen Halo" | once | Attention |
| H5 | the library could not open | W | `exclamationmark.lock` | "Couldn't open your library." / "Dictations aren't being kept." | `tray.full` "Open Dictations" (its error state has Try Again) | once per launch | Dictations |
| L1 | launch recovery finished | I | `tray.and.arrow.down` | "Recovered 1 dictation." (coalesces to "Recovered 3 dictations.") | `tray.full` "Open in Dictations" | once per launch, deferred while a dictation is live | Dictations, the status menu's "Recovered Dictations" |
| M3 | `.failed(.download)` | W | `arrow.down.circle` | "Couldn't download Parakeet Ultra." / "Couldn't reach huggingface.co." | `arrow.clockwise` "Try again" | once per failure | Settings › Models |
| M4 | `.failed(.insufficientSpace)` | W | `arrow.down.circle` | "Not enough space for Parakeet Ultra." (229.5 pt, so this notice is 322 wide) / "Needs 1.2 GB free. 0.4 GB is free." | opens Models | once | Settings › Models |
| M5 | `.failed(.integrity)` | E | `arrow.down.circle` | "Parakeet Ultra failed its check." / "Halo discarded it." | `arrow.clockwise` "Download again" | once per launch | Settings › Models, Diagnostics |

**P3, background, compact only:**

| ID | Trigger | Role | Trailing | Title (on hover) | Action | When |
|---|---|---|---|---|---|---|
| M2 | a user-started model download became ready | I | `checkmark` | "Parakeet Ultra is ready." / "Dictation runs on this Mac." | none | once, only when no Halo window that shows downloads is visible |
| M6 | several models changed together | I | `checkmark` | "2 models are ready." | none | coalesced under the key `models` |

Rules for the catalog:

- **Copy is shared with Halo's windows.**
  - Model failures reuse `ModelStoreFailure.sentence` (`App/ModelFailureText.swift`).
  - Health rows fire only when `needsAttention` would show "Halo Needs Attention".
- **Copy fits, tested.** A unit test measures every title at SF 13 Medium and every detail at SF 12, with a 90 pt middle-truncated app-name fixture and a 160 pt device-name fixture. It fails if any line exceeds 308 pt (the 400 cap less 92). It also prints which lines exceed 228 pt (the 320 column). Today that is only M4's title.
- **Privacy at the top of the screen.**
  - No notice shows transcript text, a file path or a clipboard preview.
  - App and microphone names are allowed, as they already are.
- **Later changes add their own rows,** for example an update being ready (`add-release-pipeline`), or low disk space for audio. This change ships no row for a feature that is not built.

### 5.3 Lifetimes, queueing and dictation

One notice is visible at a time.

1. **The hotkey beats everything.**
   - On key-down, a visible notice retracts in the same frame.
   - P1 is dropped (the menu line keeps it for 120 s, and the status figure shows it as unseen, 4.5). P2 and P3 are re-queued if their condition is still true.
   - Speech is handled too, not only pixels: if Halo posted an announcement in the last 3 s, the key-down interrupts it (6.1), so VoiceOver's words are not recorded into the next dictation.
2. **During capture** (warming, listening, paused, writing), only P0 from the hotkey path may show. Arriving P2 and P3 wait. A P0 replaces the live mark in the band, because capture has ended by then.
3. **After a dictation ends,** its P1 shows at once. Queued P2 and P3 wait for rest plus 1.5 s of quiet, so nothing lands on Ready or right behind a P1.
4. **Order:** P0, then P1, then P2, then P3. Within a key, the newest replaces the old one in place: the title changes over `quick` with no new entrance. Across keys, the oldest goes first.
5. **Staleness:** a queued notice re-checks its condition before it shows (a model that finished, a permission that came back). If the condition no longer holds, it is dropped silently.
6. **Rate limits:**
   - At most one P3 per 60 s.
   - The same P2 key at most once per launch or wake, unless its state changes. A show during which the user was idle (no HID input for the whole life) does not count; the re-post on the first input after that idle stretch, or on unlock, is the counted show (5.1). An unresolved P2 also stays as Aware's compact form, which is not a show and has no limit.
   - Health keys fire once per state change, not per poll.
7. **Suppression:**
   - Screen locked or asleep: nothing shows. A P1 from before sleep is dropped, except D8, which shows once after unlock.
   - **Presenting** (2.7: the automatic share signal, on by default as DESIGN.md sets it, if the spike finds a reliable one; or the manual "Hide While Presenting" mode): **nothing is drawn, P0 included.** The status item shows the attention state, the menu line keeps the text, and VoiceOver still hears the announcement. When the status item is hidden behind the housing, 2.7's fallbacks apply (the indicator decided in O16, and the durable homes in Dictations or the main window). A P0 title and detail can carry device and app names ("MacBook Pro Microphone stopped."), which must not appear on a shared screen.
   - Halo hidden for 1 hour or until relaunch: the menu line only. P0 still shows, because the user just pressed the key.
   - A full-screen app in front: P0 and P1 show (the user acted). P2 and P3 wait until it leaves.
   - A Halo window already shows the same fact (the onboarding ledger, Settings › Models, Dictations): the notch copy is suppressed (Apple HIG, Notifications, foreground rule, via `halo-notifications.md`) [M].
   - The P2 or P3 Settings switch is off: the menu line and the status figure only.
8. **An open dial or hub:**
   - A P0 or P1 replaces it in place (a swap, with the 300 ms click guard).
   - A P2 or P3 never replaces it. It waits and appears as the status figure (4.5). A click on the figure opens the notice.
9. **"Keep notices on screen"** scales the lives:
   - Standard is the table above.
   - Longer doubles them (8 to 16 s).
   - "Until I close them" removes the timer for P0 and P1. P2 and P3 keep their compact lives (6 s and 4 s), but an expanded view the user opened stays until closed, and P2 stays as the status figure until resolved. A compact wing never lingers indefinitely over the menu bar.
   - This is the WCAG 2.2.1 adjustment (Timing Adjustable, accessed 2026-12-07 via `halo-notifications.md`). The durable homes satisfy its "other means" clause.
10. **One surface per notice.** A notice's surface (notch or bar) is chosen when it is posted and kept until it closes. It never hops between them.
11. **No sound and no haptic for notices.**

### 5.4 Settings rows (shipped in the same change)

The existing section **Settings › Dictation › Notch** (`DictationSettingsView.swift`, three rows today) becomes:

| Row | Control | Default | Notes |
|---|---|---|---|
| Show Halo in | Automatic / Notch / Floating bar | Automatic | existing. Automatic now means the island when the pointer is on a notched built-in display that passes the runtime test and whose `hw.model` is a known notched model (2.1), otherwise the bar. Notch means always the built-in display's island when one exists (v1 D15), except on a `systemIslandModels` id. On an unknown model the footer reads "Halo hasn't been checked on this Mac's notch yet. Choose Notch to use it." |
| Hide automatically while presenting | toggle | on | new, the DESIGN.md fallback. It acts only if the week-one spike finds a reliable share signal. **When no automatic signal ships, this row is absent, and the one-time hint below replaces it** |
| Hide While Presenting (manual mode) | a shortcut slot here, **bound by default** (O17); the toggle lives in More and the status menu | off at launch, turned on by the user before a demo | new. Hides the notch and the bar alike, P0 included, until turned off (5.3 rule 7). Footer: "Presenting? ⌃⇧⌘H hides Halo." with the bound chord (the chord shown is a placeholder until O17) |
| Open the notch | On hover / On click | On hover | new. Footer: "Full-screen apps and an auto-hiding menu bar always open on click." |
| Trackpad feedback when the notch opens | toggle | on | new (v1 owner decision 10) |
| Show the latency after each dictation | toggle | on | existing |
| Show last dictation in the notch | toggle | on | existing. Off gives the short dial (S11), and shelf rows show the app and length |
| Show recent dictations in the notch | toggle | **off** | new (O8). Turns slot 5 into Recent and enables the hub. Disabled, with "Turn on Keep dictations in Privacy", when history is off |

**The presenting hint (second audit, finding 10).** DESIGN.md (line 556) expects the manual mode to have a default chord and to be shown once when no share signal is reliable ("Presenting? Your shortcut hides this bar"). Without that, during any undetected Zoom or Meet share the notch draws P0 and P1 notices with app and microphone names, and a hover within 120 s shows the last dictation's words, at the top centre of the shared screen, where viewers look. So, when no automatic signal ships:

- the first time the dial opens, its meta row reads "Presenting? ⌃⇧⌘H hides Halo" (162.5 pt at SF 11 [H], with the placeholder chord; the real one comes from O17), once ever, then never again;
- Settings › Dictation › Notch carries the same text as the manual mode's footer (above);
- when meetings ship, the floating bar keeps DESIGN.md's own call-time hint as well.

A new section, **Settings › General › Notices**. It applies to the notch and the floating bar alike, because both render the same catalog:

| Row | Control | Default | Notes |
|---|---|---|---|
| Show when Halo needs attention | toggle | on | P2. When off, P2 goes only to Halo Needs Attention and the status figure |
| Show background notices | toggle | on | P3 |
| Keep notices on screen | Standard / Longer / Until I close them | Standard | 5.3 rule 9 |
| Announce when listening starts | With headphones / Always / Never | With headphones (proposed, O18) | new (6.1). Footer: "On speakers, the microphone may hear VoiceOver and type its words." |
| (footer) | | | "Notices about a dictation you just made always show." P0 and P1 cannot be turned off, because they say where your words went |
| (status item hidden) | | | Settings › General shows "Halo's menu bar icon is hidden behind the camera" with the System Settings › Menu Bar link, only while 2.7 detects it |

**Settings › Dictation › Shortcuts** gains Show Halo Controls and Hide While Presenting (both bound, O5 and O17), and Undo AI Edit, Open Dictations, Next Dictation Language and Clean Up Dictation (unbound), each checked with `DictationShortcuts.refusal`. The repository rule holds: these rows ship in the same change as the features.

---

## 6. Accessibility, Reduce Motion and energy

### 6.1 Accessibility

**VoiceOver.**

- The panel exposes one `AXGroup` "Halo", whose value is the state.
- **"Listening" is an owner decision, split by output route (O18; second audit, finding 11).** The capture hub is a plain `AVAudioSinkNode` with no echo cancellation (CLAUDE.md), so VoiceOver speech from the speakers in the first second of a hold can be recorded and transcribed into the user's text. The first revision answered that by speaking nothing while the dictation reader is open. That silently removes a shipped cue: today `DictationController.announce` posts "Listening" at high priority (`Packages/HaloPlatform/Sources/HaloPlatform/Dictation/DictationController.swift` lines 707 to 724 [H], muted only by `islandOwnsAnnouncements`, line 214), DESIGN.md's floating bar table says "VoiceOver still announces "Listening"" (line 573) and its Accessibility text lists it (line 588), and add-dictation D11 specifies it. A blind push-to-talk user holding a key in another app has no other confirmation that capture started; the `AXGroup` value of a non-activating panel at the top of the screen is not reachable mid-hold. Proposed [L]:
  - **headphones** (the default output's transport is Bluetooth, or the built-in output reports its headphone data source, or another wired transport that cannot reach the built-in microphones): keep "Listening" at high priority, as today;
  - **built-in or external speakers:** stay silent while the reader is open, and set the `AXGroup` value ("Listening, into Slack" or "Listening, no text field, saving to Dictations");
  - the row "Announce when listening starts" (With headphones / Always / Never, 5.4) lets the user choose; its footer says the microphone may hear it on speakers.
  - This supersedes add-dictation D11 and changes the bar too, so DESIGN.md's floating bar table and Accessibility text are edited in the same change (7.1), with a Decisions Log row.
- **Spoken, once the dictation's audio is no longer being kept** (`announcementRequested`, v1 11.2's strings, shortened by the second audit's finding 12):
  - "No microphone input from MacBook Pro Microphone" (restored from v1: S4 fires only after 2.5 s of digital silence, so nothing audible is being captured, and a VoiceOver user cannot see S4's `mic.slash`)
  - "Dictation paused" (pause releases the dictation reader's demand, so speech is not kept)
  - "Writing", **only if processing passes about 1 s** [L]; most dictations reach Ready first
  - **"Inserted into Slack"** (was "Text inserted into Slack, 0.38 seconds"; the latency stays in the `AXGroup` value and the help tag)
  - "Dictation cancelled" (restored from v1)
- **Speech already playing at the next key-down (second audit, finding 12).** Stopping new announcements once the reader opens is not enough: an announcement posted just before key-down keeps playing into the microphone. VoiceOver dictation users often speak sentence by sentence; a P1 such as D1 can run past 2 s; and "No microphone input …" and "Dictation paused" have the same exposure when the user resumes quickly. So:
  - at key-down, if Halo posted an announcement in the last 3 s, the adapter posts a high-priority interrupting announcement whose text is a single space, and a spike records whether VoiceOver then goes quiet [L];
  - if it does not, the adapter defers medium-priority P2 and P3 announcements while a dictation is likely (within 3 s of Ready, or of Resume after Pause), and the residual P1 exposure is recorded in R16;
  - step 10 tests back-to-back holds on speakers.
- **One owner per announcement.** The notch, the floating bar and the status item never post announcements themselves:
  - the dictation adapter (the one that maps `DictationState` for every surface) posts each capture change above once, whichever surface draws it. `DictationController.announce` moves into it, and `islandOwnsAnnouncements` is deleted;
  - `NoticeCenter` posts each `HaloNotice`'s `announce` text once, whichever surface renders it: P0 and failure P1 at high priority, the rest at medium. This matches DESIGN.md (announcements come from dictation; the bar does not repeat them).
- Pointer-only reveals (Aware, a hover dial) are never announced.
- A notice is one accessibility group: title, then detail, then its action as a button with its verb label.
- A disabled button's label carries its reason.
- Shelf rows read "Dictation from 13:41 in Slack", plus the words only when "Show last dictation in the notch" is on.

**The accessible paths are the status item menu and the pinned dial.** VoiceOver users rarely reach a non-activating panel at the top of the screen. Menu parity is tested (4.7). "Show Halo Controls" opens a pinned dial, which is keyboard-navigable with O7 **only when the consuming tap's grant is held** (4.7). Without it, the dial says "Allow typing to use the keyboard here", and the status item menu is the keyboard path.

**Contrast on `island-hull` black.** Add CI pairs to `tokens.json` `contrastTests` for:

- ink-dark, ink-2-dark and ink-3-dark (ink-3 only for the still mark and disabled glyphs, never for body text)
- gold-ink-dark on `sunken-dark` (the hallmark in its cartouche)
- the warning, error and info dark tokens (badges), on `island-hull`
- **the badge edge against `island-hull` with the knockout ring** (5.1): each role tint at 3:1 non-text against black, which is what the ring guarantees wherever the badge overlaps the ink-3 mark (without it, 1.10 to 1.39:1)
- `on-graphite` on `graphite-dark` (Start, Insert)
- the hover well `sidebar-selection-dark`
- `border-hc-dark` (the pinned focus ring, and the Aware edge under Increase Contrast), at 3:1 non-text
- `border-dark` (the Aware lower edge on a black band, and the Reduce Motion hover edge), at 3:1 non-text. Computed today: `#6d7370` on `#000000` is 4.3:1, `#8c928f` is 6.6:1, and `rule-dark` `#2c322f` is 1.6:1, which is why `rule-dark` is kept out of the island

v1's accepted sub-3:1 context stop for the ghost's mark-shadow (owner decision 3) is unchanged.

**Increase Contrast:**

- High Contrast gold (`gold-ink-hc-dark` for the hallmark; the HC meter stops).
- A 1 pt `border-hc-dark` keyline below y = T.
- A 1 pt `border-hc-dark` stroke on every icon button and shelf button.
- The Aware shape gains a static 1 pt `border-hc-dark` lower edge on every background, not only on a black band. On a light transparent menu bar this light grey line under the black is what makes the edge read; a dark grey line would add nothing.

**Other settings.**

- **Differentiate Without Color:** the role is the badge's outline and inner glyph (filled circle with "i", triangle with "!", octagon with "×"), with its edge kept on black by the knockout ring (5.1); step 12 checks recognition in grayscale. States have distinct glyphs (pause badge, streak, `mic.slash`, tray, the latency number). Undo and Redo differ by arrow direction. Capture states also have a meta-row word.
- **Reduce Transparency:** no change. The island is already opaque.
- **Text:** nothing below 11 pt. The mark is never drawn below 14 pt (the hallmark's mark is 14; wing marks are 18).

### 6.2 Reduce Motion

Detected with `NSWorkspace.shared.accessibilityDisplayShouldReduceMotion`, observing `accessibilityDisplayOptionsDidChangeNotification`.

| Motion | Reduce Motion form |
|---|---|
| Aware, unfold, retract, wings out and in, notice swaps, dial ↔ hub | the settled target shape cross-fades in over `wind` (120 ms); nothing travels or grows |
| Compact hover acknowledgement (notice: +6 pt per side and deepen to T, the `chevron.down` swap; capture: deepen to T + 6, the reading lifted to ink-dark) | the acknowledged shape cross-fades in over `wind`, as every other Reduce Motion shape does (nothing travels), together with a 1 pt `border-dark` lower edge (`border-hc-dark` under Increase Contrast); the `chevron.down` cross-fade and the ink lift stay, since they are opacity and colour. Reverses on exit after 100 ms. It is never reduced to the edge alone (second audit, finding 6) |
| Content in and out | 120 ms opacity, no rise, no groups |
| Listening meter | the still listening glyph from `Design/Brand/Glyphs` (DESIGN.md: the island "keeps the still listening and processing marks") |
| Writing streak, Ready turn | still glyphs; no streak, no turn |
| `stamp` | instant, no scale; `hold` unchanged; a 120 ms fade instead of `land` |
| Hover caption, button hover, shelf row fill, copy checkmark | unchanged. They are opacity and colour, not motion |
| Haptic | unchanged. It is not motion |

### 6.3 Energy and latency budget (targets; the baselines are v1 12.1 and DESIGN.md's measurements)

| State | Running | Halo CPU target | WindowServer |
|---|---|---|---|
| Rest | one tracking area on the sensor; the shelf cache updates only on history events | about 0 percent, 0 wakeups per second attributable to the island | no updates |
| Aware, dial, hub, compact notice (settled) | event-driven mouse monitors, with an O(9) point-in-path test per event and at each shape commit (2.6); a one-shot notice timer; a static `shadowPath`; the 1 Hz download figure only while open and downloading; the 5 s off-main gap read only while a compact wing or Aware shows (2.1) | about 0 percent | none after settling |
| A transition | keyframes built once (v1 measured 0.095 ms for 70 paths [H in v1]); render-server animation for at most 378 ms | < 0.3 ms of main-thread work per transition | the transition only |
| Listening with voice | the meter's `NSView.displayLink` (it does not fire when the view is hidden); 60 Hz cap in Low Power Mode | ≤ 2 percent of a core (DESIGN.md CALayer baseline) | as the bar |
| Listening in silence over 300 ms | display link paused; woken by the audio gate's semaphore (`IslandMeterLink`, kept) | about 0 percent | about idle |
| Writing | one `CABasicAnimation` on the render server | about 0 percent | one animation |

Never: EDR, blur, offscreen passes, per-frame shadows, `numericText` timer digits, proximity effects, or anything that moves at rest.

Latency targets:

| Measure | Target | Signpost (`HaloLog.signposter`, category `latency`) |
|---|---|---|
| Hotkey to the first wing frame | ≤ 2 display frames (16.7 ms at 120 Hz), including with a 500 ms main-thread stall injected right after the hotkey handler; no window-list or AX call on this path (the gaps are cached, 2.1) | `notchFirstFrame` (new) |
| Hover commit or click to the first dial frame | < 16 ms | `notchOpen` (new) |
| Recent click to visible shelf rows | < 100 ms (the cache makes it a layout, not a query) | `notchHubOpen` (new) |
| Notice post to its first frame | ≤ 1 frame | |
| Mic to pixel | ≤ 45 ms | |
| End-to-end dictation | p50 and p95 not worse than the current figures (p50 93.5 ms, p95 110 ms, measured before the capture hub) | existing |

CLAUDE.md lists the signpost names, so it is updated in the same change.

---

## 7. From v1 to v2, and how to verify it on this Mac

### 7.1 Keep, replace, delete

`Packages/HaloUI/Sources/HaloUI/Island/`:

| File | Verdict | Why |
|---|---|---|
| `IslandPath.swift` | **replace** with `SilhouettePath` (2.2) | the flask path, with its backtracking segments and the slanted shoulder (`geometry.md` 2.2) |
| `NotchGeometry.swift` | **replace** with `NotchMetrics` (width-based N and cx, M, T, dcap, sideRoom) | correction 1 |
| `BodyWidth.swift` | **delete** | replaced by the size table in 2.3 (one expanded width, measured notices) |
| `IslandLayerTree.swift` | **rewrite** as `NotchHullLayer` | v1 had two transforms: the snapshot translated and the live path did not (`geometry.md` 2.1, `motion.md` F1, F2). Now one transform, with the model value equal to the keyframes, and the hull in a plain sublayer |
| `ChamberFill.swift` | **delete** | Writing uses the bar's streak (O4) |
| `MeterRibbon.swift` | **delete** | Listening fills from the bottom like the bar; the leading wing reuses `HourglassMarkView`'s layers (O4) |
| `DialView.swift` | **rewrite** | `Button(control.help)` drew the help sentence as the label, which made the six truncated chips (F1). Now: controls first, fixed slots, icons, the hover caption with the chord; the notice view renders `HaloNotice` |
| `IslandDial.swift` | **rewrite** | `DialCatalog` with non-optional symbols, enabled state and reason, and the slot table (4.2); no `record`; `mode` and `hide` move to More; `NoticeKind` goes |
| `SurfaceSelector.swift` | **rewrite** | the runtime test, `knownNotchModels` (fail closed, rebuilt from Apple's pages) and the `systemIslandModels` deny list replace v1's allowlist; the environment table (2.7), including presenting; keep the pointer-display logic |
| `IslandMachine.swift` | **keep, edit** | the capture states stay; processing and the Strike map to Writing and Ready; the fault-as-notice path moves to `NoticeQueue` |
| `HoverGate.swift` | **keep, extend** | rename peek to Aware; add motion arming and disarming (3.5), the compact hover acknowledgement, the compact-wing dwell, covered bands as non-targets (2.3), the click-only setting, the menu guard input, and the hub rule (never on hover) |
| `IslandMovement.swift`, `KeyframeSampler.swift` | **keep** | now actually wired: one movement per scalar (w, d, e, r), retargeted with velocity |
| `IslandPolicies.swift` | **keep, edit** | one panel spec; the settings gain the new rows |
| `MeterFollower.swift`, `SilencePause.swift`, `RiderFade.swift`, `TimerFormat.swift`, `LatencyFigure.swift` | **keep** | correct and tested |
| new: `HaloNotice.swift`, `NoticeQueue.swift`, `NoticeCatalog.swift`, `NotchLayout.swift` (2.3, the slot x table), `NotchShelf.swift` (the row model and n from dcap) | **add** | sections 2.3, 3.3, 4.2, 5.1 to 5.3; pure and clock-injected |

`App/Island/`:

| File | Verdict |
|---|---|
| `IslandHost.swift` (939 lines) | **split and rewrite.** `NotchPanel` holds the one panel and the sensor. `IslandHost` becomes a renderer of state and notice. Remove `case "record": break`. Pass the real `modelCold`, `microphoneReady` and `accessibilityTrusted` at the hotkey (F7). `hallmarkText()` takes the real engine and builds the help tag with the cleanup model |
| `IslandAX.swift`, `IslandMeterLink.swift` | **keep** |
| new `App/Notices/NoticeCenter.swift` | **add**: owns the queue and also feeds the bar. Adapters from `DictationState`, `HealthMonitor` diffs, `ResourceCoordinator.readiness`, recovery and the store opening. The single poster of notice announcements (6.1) |
| new `App/Island/RecentDictationsCache.swift` | **add**: four `DictationSummary` values, refreshed on history change events; no read on the hover or hotkey path. On `.removed(id)` and `.reloaded` it also tells `IslandHost` whether `LastTranscript.sessionID` still exists, so deleted words leave the dial (3.3 S10 rules) |
| new `App/Island/MenuBarGaps.swift` | **add**: reads gapL and gapR **off the main thread on triggers** (activation, screen parameters, wake, space change, a change to Halo's status item frame, and every 5 s only while a wing shows; 2.1), caches them, and hands changes to `NotchMetrics` for the covered bands and to the hit test (2.6). The hotkey and notice paths only read the cache. Validity: v1 4.4 (a), or its replacement if the gap spike (7.3 step 5) finds the own-item match never succeeds; empty or invalid reads are unknown, 0 |
| new `App/Island/StatusItemPlacement.swift` | **add**: detects Halo's status item behind the housing (2.7) and drives its four fallbacks (full status menu in More and Control-click, the O16 indicator, the Settings and Diagnostics line, `NoticeCenter`'s home fallback) |
| new `App/Island/PinnedKeyTap.swift` | **add**: the consuming tap, created only while pinned and only with the regime's grant (4.7); the one file lint guard 10's amended exception names |

The rest:

| Item | Verdict |
|---|---|
| `Packages/HaloUI/Sources/HaloUI/HallmarkView.swift` | **edit**: a condensed style that keeps the 14 pt mark and sets the text at wdth 75 (O10). The existing `compact` style (no mark) is unchanged |
| `Packages/HaloPlatform/.../Insertion` (the planner) | **add** a "paste this dictation's text" entry for shelf Paste, through the same planner as Paste Last. **Gated** on an independent review (7.3 step 13) |
| `App/FloatingBar/FloatingBarController.swift` | **keep, edit**: its notice card renders `HaloNotice` |
| `Packages/HaloUI/Sources/HaloUI/FloatingBar/FloatingBarModel.swift`, `FloatingBarNotice`, `FloatingBarStateMap.notice` | **migrate** into the catalog, then delete |
| `Packages/HaloUI/Sources/HaloUI/FloatingBar/HourglassMarkView.swift` | **keep**; extract its layer tree so the wing reuses the fill, streak and turn |
| `App/StatusItemController.swift` | **edit**: the menu changes in 4.7 |
| `Packages/HaloPlatform/.../Dictation/DictationController.swift`, `LastTranscript.swift` | **edit (recommended, same change)**: on `.refused` (secure field) drop or mark the words so Paste Last, Copy Last and the notch cannot reuse them; on a history delete of the last dictation, drop `LastTranscript` (3.3 S10 rules). **Also:** move `announce` (lines 707 to 724) into the one dictation adapter and delete `islandOwnsAnnouncements` (line 214); this supersedes add-dictation D11 (6.1, O18) |
| `Packages/HaloData/Sources/HaloData/DictationRecord.swift`, `App/Dictations/DictationHistory.swift` | **edit (required, same change; blocking)**: add `DictationOutcomeCode.heldSecure`, written by `outcomeCode` for `.notInserted(.secureField)`; no schema change (the column is TEXT). The exhaustive switches in `DictationsModel.outcome` (line 599) and `DictationsViewState` (lines 497 and 652) gain the case (3.3 S10 rules, S13) |
| `Scripts/lint-guards.sh` guard 10 (`inputSafety`) | **edit**: a one-file `.defaultTap` exception for `PinnedKeyTap.swift`, only if O7 or v1 D16's Esc tap ships |
| `App/WindowSnapshot.swift` | **edit**: register the new entries (7.3 step 1); it has no island entries today [H, `design-power.md`] |
| Tests: `IslandPathTests`, `NotchGeometryTests`, `IslandMaskProofTests`, `IslandSnapshotTests` and `IslandSnapshots/` | **replace** (7.2) |
| Tests: `HoverGateTests`, `IslandMovementTests` | **keep, extend** |
| Tests: `IslandTokenTests` | **edit** |
| Tests: `IslandV1Tests` | **review** case by case |
| `Design/System/tokens.json` `island` block | **edit**, then `make design`. Add `wingNotice` 40, `expandedWidth` 320, `expandedMaxWidth` 400, `noticeBody` 56, `dialBody` 138, `dialBodyShort` 72, `shelfRow` 28, `depthCap` 280 and the `unfold` spring. Change `peek` from 4 to 10. Remove `shoulder`, `bodyRadiusRest`, `processingRibbonMarkLight` / `Shadow` and `wingsLead` |
| `DESIGN.md` | **edit**: the Notch island paragraph (shape family, Aware, bar renditions, notices, tools, hub), the Motion tokens, the floating bar states table (line 573, "VoiceOver still announces "Listening"") and Accessibility text (line 588) for O18, the screen-sharing paragraph (line 556) for the bound Hide While Presenting chord and the dial's one-time hint (O17), and Decisions Log rows for O1 to O18 |
| `CLAUDE.md` | **edit**: the signpost list and the island's status line |
| `openspec/` | **new change** `revise-notch-island` |

On the OpenSpec change:

- It supersedes the unfinished parts of `add-notch-island`.
- It keeps that change's spikes, which were never run, as its own on-device tasks: 5.6, 7.6, 8.4, 8.5, 11.2 and 13.1 to 13.5.
- **It is a proposal, not done here:** the repository is read-only for this note.

### 7.2 Tests in the change

- **Pure (`HaloUI`, Swift Testing).**
  - `SilhouettePathTests`: nine elements for every state, including degenerate radii; the box centred on x = 0 within 1/s; the housing inside every shape; no backtracking.
  - `NotchMetricsTests`: this Mac (1728 × 1117, 771 / 772, H 32, M 34); More Space; M = 0; missing auxiliary areas; a screen not at the origin (left of and above the main display); a 13 inch Air at 956 tall (n = 2). **The gaps are inputs, not constants:** fixtures at gapR = 0 (unknown), 25 and 49, each asserting the coverage formula max(0, X − g) for every state in 2.3 and the covered bands handed to hit-testing.
  - `MenuBarGapsTests`: an empty layer-25 list, a list without Halo's own item, and a window spanning the housing are all unknown (0), never "all free". **New fixtures (second audit, finding 1):** an owner set that is all Control Center with no window for Halo's pid (this Mac's real shape) is unknown under v1's test; Halo's own item hidden behind the housing (frame x 905 to 943 against a housing of 771 to 956) is unknown; and, for the replacement test, a strip read that disagrees with a second read 100 ms later is unknown.
  - **Hotkey path makes no gap read (finding 3):** with a counting fake for the window list and the AX reader, a hotkey from rest through the first wing frame makes zero calls; a fake gaps refresh that returns a new value updates the covered bands and re-runs the hit test.
  - `StatusItemPlacementTests` (finding 2): an injected status item frame inside the housing grown by 1 pt, and one outside the menu bar strip, are "hidden"; then More carries Settings… and Quit Halo, the Settings and Diagnostics line is present, `NoticeCenter` homes fall back to Dictations or the main window, and presenting or Hidden selects the O16 indicator.
  - `SurfaceSelectorTests`: a known notched id passes; an unknown id (for example a made-up Mac19,1 with a notch) gets the floating bar on Automatic and the notch on Notch; a `systemIslandModels` id gets the bar even on Notch.
  - Slot table: every control has a symbol and a label; no slot holds a no-op; push-to-talk has no Pause; each slot keeps its x in every layout; the row fits 296; slot 4 is Undo AI Edit with history on and Paste as Spoken with history off; a last dictation refused by a password field, or deleted, leaves slots 2 to 4 empty and the hub row without a preview or buttons. **Outcome meta rows (finding 8):** within 120 s of D1 to D11 the S10 or S11 meta row carries its outcome prefix (S10 rules table), and after 120 s it does not; the status figure shows an unseen P1 within 120 s, ranked below an unresolved P2 and above a download.
  - **Store-backed hub, password field (finding 9; blocking):** with a real temporary `LocalStore`, dictate into a fake secure field (the outcome `notInserted(.secureField)`), make one more dictation, close and reopen the store (dropping `LastTranscript`), and open the hub: the row reads "Password field · <time>", with no preview, no Copy and no Paste. A row seeded as `.held` (legacy) also has no preview and no buttons.
  - `NoticeQueueTests`: hotkey preemption, P1 drop, P2 requeue, coalescing, staleness, rate limits, lock, hidden, full screen, an open dial (the status figure), "Keep notices on screen", one surface per notice. New cases: **a P2 at rest never reaches the expanded state without a hover, click or shortcut input** (and stays compact for its whole life); **a P0 while presenting draws nothing** while the menu line and announcement still receive it; a P0 while hidden for 1 hour still shows. **Finding 7:** a P2 posted while the user is idle (injected HID idle time longer than its life) shows compact again on the first input after it, and that show is the one the rate limit counts; a P2 shown while the user was active is not re-posted; Aware over an unresolved P2 shows its badge and glyph, and Aware with none shows no content.
  - **Announcements (findings 11, 12):** with a fake output route, "Listening" is posted on headphones and not on speakers under the default setting; "Inserted into Slack" has no latency; "Writing" is posted only past the threshold; a key-down within 3 s of any Halo announcement posts the interrupting announcement.
  - **Hit test without an event (finding 4):** the shape grows under a fixed pointer with no mouse event (a P1 unfold, capture wings, `BodyClickGate` opening), and `ignoresMouseEvents` is false on the next run-loop turn; it shrinks away from the pointer, and `ignoresMouseEvents` is true on the next turn; a gaps refresh that turns the pointer's spot into a covered band flips it to true.
  - `HoverGateTests` arming cases, each asserting that no dial or capturing dial opens: a stationary pointer in the sensor through Ready, land and rest; hands-free capture wings appearing under a still pointer; Esc closing a pinned dial with the pointer inside; a notice timing out under a still pointer. And that one fresh motion event inside re-arms the dwell. Plus: a pointer in a covered band arms nothing.
  - Copy fit (5.2), including the outcome meta rows, the presenting hint and the hidden-status-item line at SF 11 against 296, and hallmark fit (the longest engine name with a five-character figure ≤ 296).
  - Spring sampler: no frame narrower than the housing, and velocity continuous across retargets at 50, 120 and 250 ms.
  - `HoverGateTests` extended: the hub never opens from any hover sequence.
  - Pinned keys (with O7): the tap does not exist unless pinned; only Esc, the arrows and Return are consumed; any other key passes through and unpins. **No-grant case** (a fake grant probe per regime returning false): no tap is created, the pinned dial still opens, its meta row is "Allow typing to use the keyboard here" with the Privacy action, and the shortcut pressed again closes it. The same for a tap that is disabled while pinned.
- **Hosted (the test v1 lacked).**
  - Build the production `NotchPanel` and view at this Mac's fixture metrics, through the same `layout` call the app runs.
  - **Renderer: `CARenderer` offscreen**, as `IslandMaskProofTests` already does. Not `cacheDisplay(in:to:)` or `CALayer.render(in:)`: the hull is a manually added `CAShapeLayer` and the content is clipped by a `CAShapeLayer` mask, and Apple's `render(in:)` reference says layers with a mask are not rendered [M]; v1's own test falls back to `CARenderer` for that reason (`Packages/HaloUI/Tests/HaloUITests/IslandMaskProofTests.swift` lines 33 to 35 [H]). Both of those calls also draw model values, so a capture "at 120 ms" of a running animation would show the settled target. An `SCScreenshotManager` capture of the real ordered-front panel in the hosted app is the alternative, if CI's session allows it.
  - **Self-check first:** the existing mask-proof case (content outside a half mask must be empty) runs in the same suite with the same renderer, and the suite fails if the renderer ignores the mask, so the main assertions can never pass on an unmasked image.
  - Assert that, in row y = H/2, the black run spans `[Pw/2 − w, Pw/2 + w]` to within one pixel, symmetric.
  - Assert that, in row y = T + 10, every content pixel lies inside the black run.
  - Run it for compact, notice, dial, hub, and **mid-spring frames at 50, 120 and 250 ms**. For those, sample the spring with `KeyframeSampler` at each time, set the sampled (w, d, e, r) as the model path on both the hull and the mask with actions disabled (`CATransaction.setDisableActions(true)`), then render. That tests the exact shapes the render server will pass through, without depending on presentation state.
  - **Deleted words:** delete the last dictation through a fake history (post `.removed(id)` for `LastTranscript.sessionID`), then open the dial by click: no dictation text is rendered, and slots 2 to 4 are empty.
- **Shelf cache.** A history change event refreshes the cache. Opening the hub performs no store read (a fake store counts calls).

### 7.3 On-device verification (this Mac first; an owner or agent run on an idle Mac)

Each step records its result in the change's `design.md`.

**Step 1. Snapshots** (`make snapshots`, whole-window PNGs, light and dark).

- Register one entry per sketch, including:
  - S1; S2 to S7 (listening low and high); S8 per role; writing
  - S10, S10h, S11, S12 (toggle and push-to-talk), writing dial
  - S13 with n = 3, n = 2 and text off; the status figure (downloading, P2)
  - every notice in 5.2, compact and expanded
  - the compact hover acknowledgement: compact capture (T + 6, the reading in ink-dark) and a compact notice (+6 per side, with `chevron.down`), each also at M = 0 and in its Reduce Motion form (the acknowledged shape plus the `border-dark` edge)
  - S11 for a password-field dictation ("Not typed into a password field") and the pinned dial without the key grant
  - S10 and S11 with each outcome meta row (D1 with "Microsoft Word", D2, D6, D10), and the status figure showing an unseen P1
  - S13 with a `heldSecure` row and a legacy `.held` row; Aware over an unresolved P2 (H2); the dial with the one-time presenting hint
  - each role badge with its knockout ring, at 9 and 11 pt, also with the Grayscale colour filter applied to the PNG
- Each entry renders over two menu bar backdrops, a white wallpaper and a dark one, because macOS 26's bar is transparent.
- **Pass:** the shape is symmetric about the panel centre; there is no text outside the black; no string truncates except the dictation text and the shelf previews, which truncate by design.

**Step 2. Hosted live-path render** (7.2), on this Mac's metrics.

**Step 3. Overlay against the real notch** (replaces v1 task 13.1 for the 16 inch).

- A Debug launch argument, `-HaloNotchOverlay YES`, draws:
  - a 1 pt magenta stroke on the predicted housing rect;
  - a 1 pt cyan stroke 1 pt outside the current silhouette.
- Under the menu bar, show a full-screen white page. Hold each state with a Debug fixture feed, as `make snapshots` does.
- Macro-photograph the notch from 10 cm, with the room lights off and on.
- **Pass:**
  - The magenta is fully hidden by the hardware on all sides.
  - The cyan sits flush, with no dark gap and no overlap.
  - The ears read as continuous with the bezel.
- From these photos, choose and record: the expanded radius (12 or 20) and ear (5 or 10) for O3, and the Aware lean between 4 and 10 for O11.
- **Hover acknowledgement visibility (second audit, finding 6).** In the macro photo and in a screen recording on a light and on a dark transparent menu bar, toggle each compact acknowledgement (capture and notice, and at M = 0). **Pass:** the change is visible at normal viewing distance (about 50 cm) to the person running the step and to one other person, without being told where to look. Record the chosen sizes (O15; default notice +6 per side, capture T + 6).

**Step 4. Screenshot axis check (automatic).**

- **Prerequisite:** `screencapture` needs Screen Recording for the terminal that runs it. The owner grants it once in System Settings. Agents never run `tccutil`. (The second audit could not run it: `CGPreflightScreenCaptureAccess` was false for its shell and `screencapture` returned "could not create image from rect" [H, audit2 `sc.swift`, 2026-12-07].)
- **Run under `-HaloNotchOverlay YES`**, which sets the panel's `sharingType` to `.readOnly` (2.5, Debug only). The shipped `.none` may be left out of the capture, in which case the row at y = 16 pt holds no Halo pixels and the check fails, or passes vacuously.
- **Record once on 26.1** whether a `.none` window appears in `screencapture` (`sc.swift` draws a red `.none` panel beside a green default one). The answer also tells the presenting work (2.7) how far `.none` can be trusted.
- Capture with `screencapture -x -R 600,0,528,300 <file>` for each state.
- A small Swift script, or `/usr/bin/python3 -I`, reads the image row at y = 16 pt (device row 32).
- **Control assertion first:** the step fails if the captured row contains no black run at all, so it can never pass on an image without Halo in it.
- **Pass:**
  - The black run is centred on crop column 527 (global device column 1727, cx 863.5 × 2) within 1 px.
  - For compact capture, it spans global device columns 1428 to 2026 (walls at ±149.5 pt).
  - The run's width matches 2w within 2 px.
  - Row 2(T + 10) has no non-black content pixel outside the run.
- The hardware is invisible to `screencapture`, so this checks everything except the hardware fit.

**Step 5. Matrix.** Repeat steps 3 and 4 with:

- Display scaling at Default and More Space.
- Menu bar auto-hide in each of macOS 26's modes (the M = 0 cases are click only).
- A full-screen Safari window and a full-screen video (level 27 visible, click only, the Aware lower edge visible).
- **An external display set as main with the lid open, placed left of and above the built-in.** `cx` must still land on the built-in notch within 1 px. This confirms correction 1. If it does not, `NotchMetrics.live` converts the auxiliary areas, and the finding goes into `geometry.md`.
- Clamshell: the floating bar takes over.
- "Show menu bar background" on and off, with light and dark appearance.
- **Gap spike (run first; second audit, finding 1).** On an uncrowded bar (quit other menu bar apps until Halo's item sits right of the housing and `occlusionState` contains `.visible`), record Halo's converted status item frame and every layer-25 bound, over at least 20 reads across activation, space and wake changes. Record whether the frame ever matches a Control Center bound within 1 pt on x and width. **If it never matches,** replace v1's test with 2.1's strip test before building on it, and record the change.
- **Status item gaps:** add and remove status items (a text or timer item too) so the right gap is about 0, 25 and 49 pt. Pass: **where the read is valid**, it matches the bounds within 1 pt; where it is unknown (this Mac today), the whole wing beyond the housing is a covered band. In both cases a click on a status item under a compact wing's covered band opens that item's menu.
- **Crowded bar (second audit, finding 2).** Fill the right side until macOS places Halo's status item behind the housing (as `si.swift` found at x 905 to 943). Pass: 2.7's detection fires; More and Control-click on the notch carry Settings… and Quit Halo; Settings › General and Diagnostics show "Halo's menu bar icon is hidden behind the camera"; a dictation while Hidden or in the manual presenting mode shows the O16 indicator; a P1 while presenting is reachable in Dictations.
- **Presenting:** share the screen in Zoom, in Meet in Chrome, and record it with QuickTime, then trigger a P0 (press the hotkey with the microphone unplugged or denied). Pass: nothing from Halo appears in the shared or recorded image or on the screen, the status item shows the attention state, and the menu line holds the text. Run it with the manual mode, and with the automatic signal if the spike finds one.
- **Presenting hint (second audit, finding 10).** On a fresh defaults suite with no automatic signal: open the dial. Pass: its meta row reads "Presenting? <chord> hides Halo" with the bound O17 chord, once; the second and later opens show the normal meta row; the Settings footer names the same chord; pressing the chord hides the notch and the bar.

**Step 6. Click-through and focus.**

- With the dial open over Safari, click a browser tab 20 pt outside the bottom-right corner. **Pass:** the tab activates and the dial closes.
- Click a status item to the right of the ear, outside the ink. **Pass:** the item's menu opens.
- In compact capture, click the housing. **Pass:** S12 opens. Then click the wing beyond the housing. **Pass, only on a side with a valid gap read:** S12 opens. On a side whose read is unknown (this Mac today, 2.1), the click passes through to the status item or menu bar underneath, and that is the pass.
- With Halo inactive and TextEdit frontmost, use Start, Paste, More and Microphone (v1 task 8.4's pop-up spike). **Pass:** TextEdit stays frontmost and keeps its caret. Check this with `lsappinfo info -only name "$(lsappinfo front)"`, which needs no Automation consent.

**Step 7. Hover trace** (v1 task 7.6, spike 5).

- Log 30 minutes of normal menu bar use, plus 20 deliberate reaches, 10 "open a menu, slide into the notch" moves, and 10 reaches that rest on Recent.
- Replay them through `HoverGate`.
- **Stationary pointer, live (not a replay, because a replay contains only real movement):** park the pointer at the top centre, then (a) finish a push-to-talk dictation through Ready and rest, (b) start a hands-free dictation so the wings grow under the pointer, (c) let a P2 notice time out, (d) pin the dial and press Esc. Leave the pointer still for 5 s after each.
- **Stationary clicks (second audit, finding 4):** in each stationary case, and with a P1 unfolding under the parked pointer, click without moving at once after the shape settles and again after 300 ms. Record where each click lands.
- **Pass:** 0 false dial opens, at most 1 false Aware per 10 minutes, every deliberate reach Aware within 120 ms, the hub never opens on hover, and nothing opens in any stationary case. Every stationary click on drawn black (a notice action, the capture wings' targets) reaches Halo, and every click where the black has just left reaches the app or menu underneath.

**Step 8. Latency.**

- Measure the 6.3 targets.
- For hotkey latency, use `notchFirstFrame` with a Debug-injected 500 ms main-thread stall right after the hotkey handler (v1 task 5.6). Cross-check with a 240 fps phone video with the key in frame.
- For opening, measure `notchOpen` and `notchHubOpen` in Instruments over 50 opens each. **Pass:** p95 < 16 ms to the first frame and < 100 ms to the shelf rows.

**Step 9. Energy** (never in CI).

| Run | Pass |
|---|---|
| 10 minutes at rest: `sudo powermetrics --samplers tasks --show-process-energy -i 1000 -n 600`, island on against island off | no measurable difference in Halo wakeups |
| 60 s with the hub pinned open and static, with Quartz Debug "Flash screen updates" on | no updates after the settle |
| One hour of listening at 120 Hz and 60 Hz, and in Low Power Mode (v1 task 11.2) | Halo ≤ 2 percent of a core while voiced |
| Instruments Animation Hitches over 50 open and close cycles, and 50 dial ↔ hub cycles | 0 hitches |

**Step 10. Accessibility pass.**

- VoiceOver: the announcements and notice groups; status menu parity; each announcement heard once, whichever surface is showing.
- **VoiceOver echo check:** with VoiceOver on and the built-in speakers (no headphones), hold Fn and say one sentence, five times, into TextEdit. Pass: no transcript contains VoiceOver's speech, and "Listening" is not spoken during the hold (default setting, O18).
- **Headphones route (second audit, finding 11):** repeat with wired headphones and with Bluetooth headphones. Pass: "Listening" is spoken at each key-down, and no transcript contains it.
- **Back-to-back holds (second audit, finding 12):** on built-in speakers, press Fn within 0.3 s, 1 s and 2 s of (a) Ready's "Inserted into …", (b) a P1 announcement such as D1, and (c) Resume after Pause, five times each. Pass: no VoiceOver words appear in any transcript. Record whether the single-space interrupting announcement silences VoiceOver on 26.1; if it does not, re-run with the deferral fallback (6.1) and record the residual P1 case in R16.
- Reduce Motion: nothing travels.
- Increase Contrast: the keylines and button strokes.
- Differentiate Without Color.

**Step 11. Pinned keys** (only with O7, after v1 task 8.5's event-tap spike).

- Pin the dial over TextEdit. **Pass:**
  - The arrows move the ring and Return activates the control.
  - A typed letter reaches TextEdit and unpins the dial.
  - Pinned over full-screen video, Esc closes the dial and the video stays full screen.
  - With the dial opened by the pointer (not pinned), TextEdit gets Esc and the arrows.
- **No grant** (a user who skipped the typing step; on this Mac, a second macOS user account without Accessibility, since agents never run `tccutil`): pin the dial over TextEdit. Pass: the dial opens with "Allow typing to use the keyboard here", the arrows and Esc reach TextEdit, and the shortcut pressed again closes the dial.
- Repeat both cases on macOS 27.0 to 27.2 and 27.3 or later when a Mac on those releases is available, and record each regime's real grant in 4.7's table.

**Step 12. Glyph check.**

- Five daily dictation users name each tool from its icon, before hovering, at normal viewing distance.
- An icon that fewer than 4 of 5 recognise gets a new symbol, or relies on the caption.
- This applies especially to `rectangle.stack`, `tray.full` and `mic.and.signal.meter` beside `mic.fill`.
- Recorded, not blocking.
- **Badge recognition without colour (second audit, finding 13):** with the Grayscale colour filter on (System Settings › Accessibility › Display › Color Filters), the same five users name the role (information, warning, error) of each compact badge on the notch. Pass: 4 of 5 for each role. If not, the badge size or symbols change and the step re-runs.

**Step 13. The shelf Paste gate.**

- An independent review of the new insertion-path entry checks three things:
  - It uses the same planner as Paste Last.
  - It refuses secure fields.
  - It names the frontmost app at click time.
- Then a device run pastes from the shelf into TextEdit, Safari, Slack and a password field (which is refused).
- **Pass:** the review is approved, and the device run inserts into the named app only. **If not,** the shelf ships with Copy and open-in-Dictations only, and the change records it.
- **Password-field words (blocking, independent of the shelf gate):** in Safari, focus a password field, hands-free dictate one sentence (so focus is in the field at insertion time), then hover the notch, click it, and press ⌃⌘V in TextEdit. Pass: the notch shows "Not typed into a password field" and no words, Paste and Copy are absent, the hub row (if on) has no preview, and ⌃⌘V pastes nothing from that dictation (once the recommended controller change ships).
- **Password-field words after another dictation and after a relaunch (second audit, finding 9; blocking):** with the hub on, repeat the password-field dictation, then dictate one more sentence into TextEdit, and open the hub. Then quit and reopen Halo and open the hub again. Pass both times: the password dictation's row reads "Password field · <time>", with no preview, no Copy and no Paste.

---

## 8. Risks, owner decisions and open questions

### 8.1 Risks

| # | Risk | Mitigation |
|---|---|---|
| R1 | The expanded shape covers status items near the notch while open: max(0, 72.5 − g) pt at 320 and up to max(0, 112.5 − g) for a 400 pt notice, where g is the gap at that moment (47.5 and 87.5 pt at the audit's 25 pt read). Every notch app gets this complaint (boring.notch #940, Alcove; `prior-art.md` 3.3) [M] | **Accepted, and said so.** Expanded states open only on intent or for a P0 or P1 answer Halo owes; P2 and P3 never expand on their own. The sweep filter keeps a pointer heading for a status item from opening the notch. A band click or a click outside closes it, and the click outside still reaches its target. After the copy changes, only M4 grows past 320. If it still bothers people, a later variant draws the expanded body below the bar with a concave fillet at T |
| R2 | Compact wings are drawn over status items whenever the gap is smaller than the wing: compact capture covers max(0, 62 − g) pt for a dictation's length, a compact notice max(0, 46 − g) pt for 4 to 6 s (37 and 21 pt at the 25 pt read). The coverage is visual; the gap changes with every status item added or resized | **Covered bands are click-through** in every compact state and Aware (2.3, 2.6, O9), so a click aimed at a hidden item still reaches it. The black stays symmetric, so the item is hidden while the wing is up. Gaps are read off the main thread on triggers and cached (2.1), never on the hotkey path; an unknown gap counts as 0, which makes the whole wing beyond the housing click-through. On this Mac today every read is unknown, so that is the designed default |
| R3 | The transparent macOS 26 menu bar exposes every edge on light wallpapers | Exact axis and ears; steps 3 to 5 |
| R4 | `#000000` on an LCD MacBook Air shows a grey seam beside the true-black notch in a dark room (v1 task 13.2, open) | Measure. If needed, the compact band shrinks toward the Aware shape on LCD models |
| R5 | A Mac with a system island: Halo must not draw a second notch there (`geometry.md` 8). This covers the October 2026 MacBook Pro and any later Mac that draws its own island | **Fail closed** (2.1): the island needs `hw.model` in `knownNotchModels` (or "Show Halo in: Notch"), so any unknown id gets the floating bar; `systemIslandModels` (Mac17,10 to 17,13, inferred [M]) is a second check that overrides even Notch; a runtime probe becomes a third check once v1 task 13.5 reads `hw.model`, `safeAreaInsets`, the auxiliary areas and the WindowServer windows over the housing on a system-island Mac. Cost: a new notched Mac without an island starts on the bar until Halo adds its id |
| R6 | macOS 27's single-window menu bar hides status item bounds, so the gaps become unknown | Unknown counts as 0. Brief states are unaffected. Notices still use 40 pt wings. Recheck step 5 on 27.x |
| R7 | `NSMenu.popUp` from a non-activating panel may activate Halo | Spike (step 6); the fallback is a second icon row and an in-notch microphone list (4.6) |
| R8 | Global mouse monitors run for a whole hands-free dictation | Event-driven, O(9) per event, removed at rest; measured in step 9 |
| R9 | Radius 12 may read boxy against the hardware | Macro-photo A/B against 20 (O3) |
| R10 | The hub shows older words at the top of a screen others can see | Off by default (O8); never on hover; one line per row; app and length only when "Show last dictation in the notch" is off |
| R11 | Shelf Paste pastes into the wrong app | The label names the frontmost app at click time; the same planner as Paste Last, which refuses secure fields; the review gate (step 13) |
| R12 | The pinned-key event tap swallows keys a user meant for their app; or, without its grant, the keyboard path fails silently | Only while pinned, only Esc, the arrows and Return; any other key passes through and unpins; owner decision O7; step 11. Without the grant no tap is made and the dial says so (4.7). Lint guard 10 gets a one-file exception, recorded in the change |
| R15 | A dictation's words appear in the notch when they should not: refused by a password field, deleted by the user, or old | S10 rules (3.3): never for `notInserted(.secureField)`, gone on `.removed` or `.reloaded`, and shown on hover only within 120 s (O13). The hub reads the stored `heldSecure` code, and legacy `.held` rows show no preview, so the words cannot reach the shelf after one more dictation or a relaunch (second audit, finding 9); tests in 7.2 (store-backed) and step 13 |
| R16 | VoiceOver speech is recorded into a dictation | "Listening" only on headphones by default (O18); nothing else spoken while the dictation's audio is kept; shorter post-dictation strings; an interrupting announcement at key-down within 3 s of Halo's last one, or deferral of P2 and P3 speech if that spike fails (6.1). **Residual:** if VoiceOver cannot be interrupted, a P1 announcement still playing at the next key-down on speakers can be recorded; step 10's back-to-back runs measure it |
| R17 | Halo's status item is parked behind the housing on a crowded bar, so its capture dot, notice line, Settings and Quit are unreachable (second audit, finding 2) | Detected from the item's frame (2.7), not `occlusionState`; More and Control-click carry the full status menu; the O16 indicator while presenting or hidden; Settings and Diagnostics say so with the Menu Bar link; notice homes fall back to Dictations or the main window; step 5 crowded bar |
| R18 | During an undetected screen share, the notch shows notices with names, and the last dictation's words on hover (second audit, finding 10) | Hide While Presenting has a bound default chord (O17) and a one-time hint in the dial and Settings when no automatic signal ships (5.4); step 5 |
| R13 | SwiftUI content in a CA-masked hosting view drops frames during `unfold` | Content is laid out once and only fades; measured in step 9 |
| R14 | The condensed hallmark (wdth 75) reads differently from hallmarks elsewhere | It keeps the mark, the face and the size; only the width axis changes, as the onboarding ledger already does. Reviewed in the step 1 snapshots |

### 8.2 Owner decisions (each needs a DESIGN.md Decisions Log row)

| # | Decision | Default proposed here | Alternative on record |
|---|---|---|---|
| O1 | New `unfold` spring | 0.32, bounce 0, no axis stagger; fallback `wingsLead` 0.24 | `design-power.md`'s bounce 0.10 with a 60 ms width-then-depth stagger (one judge's choice) |
| O2 | Notice lives | actionable 6 s, info 4 s, plus "Keep notices on screen" | DESIGN.md's 4 s for all |
| O3 | Expanded corner radius and ear | 12 and 5 (existing tokens), confirmed by the macro photo | 20 and 10 (new tokens) |
| O4 | The island adopts the bar's Listening fill, Writing streak and Ready half turn, replacing v1's waist-outward meter, dimmed ribbon and solid chamber (amends v1 owner decisions 15 and 20, the Strike's chamber step, and DESIGN.md's Notch island paragraph) | adopt | |
| O5 | The default chord for "Show Halo Controls" | chosen from collision-checked candidates | |
| O6 | Compact notice wing width 40 (new token) | adopt: the narrowest wing that holds the mark (38) and one reading, so it covers 16 pt less of the menu bar than 56 at any gap | 56 (the capture width) |
| O7 | Pinned keys | Esc, arrows and Return, after spikes 8.4 and 8.5 pass on 26.1 | Esc only (v1 D16) |
| O8 | Recent dictations in the notch | off by default; click only | on by default (`design-power.md`) |
| O9 | A compact wing over a status item | **changed after the audit:** the covered band (beyond the measured gap) is click-through in every compact state and Aware (v1 4.4(c), widened to notice wings) | what you see is what you hit (the first v2 draft) |
| O13 | When the dial shows the last dictation's words | a hover shows them only within 120 s of the dictation; a click or the shortcut always does; never for a password field or deleted words | words on every hover while "Show last dictation in the notch" is on |
| O14 | P2 notices | compact only; expanded on hover, click or the shortcut | unfold once on their own (the first v2 draft), with full-screen and presenting suppression |
| O10 | The notch hallmark at Martian Mono wdth 75, keeping the 14 pt mark, with the cleanup model in the help tag | adopt | a 324 pt expanded width at wdth 87.5 (still fails "Parakeet TDT v2 · 12.40 s" at 312.9 pt) |
| O11 | Aware lean | +10 pt per side, tuned between 4 and 10 from the photo | +4 (the old `island.peek`) |
| O12 | Haptic pattern | `.generic` (v1 owner decision 10), A/B on device | `.alignment` |
| O15 | Compact hover acknowledgement size (second audit, finding 6) | notice: +6 pt per side and deepen to T, with `chevron.down`; capture: deepen to T + 6 with the reading lifted to ink-dark; plus the `border-dark` edge when T = H; tuned from step 3's visibility pass, recorded with O11 | the first revision's 2 pt deepen (rejected: the same motion as v1's invisible peek) |
| O16 | Capture indicator when Halo's status item is hidden behind the housing while presenting or hidden (second audit, finding 2) | the floating bar's push-to-talk state (112 × 36, live mark, no label, no words or names) only while a dictation captures | the system microphone indicator alone |
| O17 | Hide While Presenting default chord (second audit, finding 10) | bound, from the same collision-checked candidates as O5, avoiding ⌃⌥ (VoiceOver); with the dial's one-time hint and the Settings footer when no automatic signal ships | unbound (the first revision; nothing tells the user the mode exists) |
| O18 | "Listening" announcement (second audit, finding 11; supersedes add-dictation D11; changes DESIGN.md's floating bar table and Accessibility text) | split by output route [L]: spoken on headphones, silent on speakers with the `AXGroup` value; the "Announce when listening starts" row (With headphones / Always / Never) | always spoken (today, D11), or never spoken (the first revision) |

### 8.3 Open questions

- **Q1.** Is `auxiliaryTopLeftArea` reported in global or in screen-local coordinates? Correction 1 makes the design independent of the answer, and step 5 records it.
- **Q2.** The exact Aware lean, between 4 and 10 pt per side, from the photos and a week of use (O11).
- **Q3.** For Dictations, `tray.full` (here) or `clock.arrow.circlepath` (`controls.md`)? Should the main sidebar's `mic` change to match?
- **Q4.** Is Focus state readable without a new permission, so P3 could respect it? This is unverified. Until then, the Notices switches are the control.
- **Q5.** "Replace with your words" (⌘Z, then paste the raw words) after Undo AI Edit is safe only after verified read-back (v1 F2). It is not in this design.
- **Q6.** Lock during a push-to-talk hold needs a new `DictationMachine` event. Its slot stays reserved and empty.
- **Q7.** Should the shelf show 4 rows on tall displays? This Mac's dcap allows only 3 at the current body. Three is the cap for calm.
- **Q8.** A later change could let other apps or agents post activity into the notch. It is out of scope by the owner's direction of 2026-12-07.
- **Q9.** Should there be a hub equivalent on the floating bar, for external displays and Macs without a notch? Today they have the status item menu and the shortcuts.
- **Q10.** Does `mic.and.signal.meter` read as "choose a microphone" next to Start's `mic.fill`? Step 12 decides.
- **Q11.** Should dictation history keep the words of a dictation refused by a password field at all? Today `historyTranscribed` stores them before insertion (3.3). The notch never shows them either way, now enforced through the stored `heldSecure` code (S10 rules); this is a history and Privacy Policy question for the owner. **Recommendation (second audit, finding 9):** do not keep them. Store the row with `heldSecure` and no text, which removes the leak at its source rather than in each reader (the hub, Dictations, search, export).
- **Q13.** Does a high-priority announcement whose text is a single space interrupt VoiceOver speech on 26.1 (6.1)? And does reading the default output's transport and data source (Bluetooth, built-in headphones) give a reliable headphones signal for O18? Both are [L] until step 10.
- **Q14.** Does `CGEventSource.secondsSinceLastEventType` with `kCGAnyInputEventType` need any permission on 26.1 and 27.x (5.1's return re-post)?
- **Q12.** Which grant does a consuming key tap need on macOS 27.0 to 27.2 and on 27.3 and later? 4.7's table is [M] until task 8.5 runs on each regime. And do Carbon hot keys for unmodified Esc, arrows and Return work while pinned on 26.1 without any grant?

---

## Audit record

### First audit (2026-12-07)

An independent audit of this design on 2026-12-07 returned 14 findings (1 blocking, 13 serious). All were applied in place on 2026-12-07. Each was re-checked against the repository (`develop` f5c4f01) or this Mac before it was applied; what was re-checked is stated per row.

| # | Severity | Finding | Verdict and re-check | What changed (sections) |
|---|---|---|---|---|
| 1 | serious | The right menu bar gap was treated as a constant 49 pt; the audit read 25 pt | **Confirmed, and stronger.** Re-read with `CGWindowListCopyWindowInfo` (layer 25, bounds only, no Screen Recording): 57 pt at one read (nearest on-screen item at x 1013), and three later reads returned no on-screen layer-25 windows at all. The full window list still held the audit's 45 pt item at x 981 off screen. So the gap moves through the day, and an empty read must count as unknown, never as free. Script: scratchpad `notchaudit/gap.swift`, `on.swift`, `layers.swift` (not durable) | 2.1 gap row; 2.3 table rebuilt on X = w + e − N/2 and max(0, X − g), with examples at 0, 25, 49 and 57; the explicit g < X rule (covered bands click-through in compact states and Aware; coverage accepted in expanded states); corrections 4 and 6; 2.6; 3.1 legend; O6, O9; R1, R2; 7.1 `MenuBarGaps`; 7.2 fixtures at 0, 25, 49 and `MenuBarGapsTests`; step 5 |
| 2 | serious | The system-island deny list fails open on unknown future Macs | **Confirmed.** `geometry.md` 9 says unknown notched models "work on day one", which is also true of an unknown island Mac | 2.1 detection: `knownNotchModels` allowlist from Apple's pages (fail closed), deny list as a second check that overrides Notch, a runtime probe after 13.5; 2.7 formula and table; 5.4 footer; 7.1; 7.2 `SurfaceSelectorTests`; R5 |
| 3 | serious | The hosted live-path test used `cacheDisplay`, which may skip the CA mask and draws model values, not mid-spring frames | **Confirmed** in `IslandMaskProofTests.swift` lines 33 to 35 (the `CARenderer` fallback and its comment). Apple's `render(in:)` reference could not be re-fetched today (the docs host was blocked from this session), so that claim stays [M] | 7.2 Hosted: `CARenderer` (or `SCScreenshotManager`), the mask-proof self-check, sampled (w, d, e, r) set as model values with actions disabled |
| 4 | serious | The pinned dial's consuming tap needs a grant Halo may not hold, with no fallback | **Confirmed, and one more constraint:** lint guard 10 (`inputSafety`) rejects `.defaultTap` in every source file today, and Halo's only tap is `.listenOnly` (`KeyEventTap.swift`). `PermissionRegime` has the three regimes named in the finding | S14; 4.7 grant table per regime, fallback, guard 10 amendment, Carbon hot key alternative to spike; 6.1; 7.1 `PinnedKeyTap`, lint guard row; 7.2 no-grant tests; step 11; R12; Q12 |
| 5 | serious | P2 auto-expand contradicts "rich only on intent" | **Confirmed.** Resolved together with finding 10, which asked for the opposite fix (see below) | Summary 4; Principle 3; S8; 3.4 Open triggers; 5.1 table and its rule; 5.3 rule 9; 7.2 `NoticeQueueTests`; R1; O14 |
| 6 | serious | A parked pointer opens the dial without intent | **Confirmed**: 3.5 had no arming rule, and step 7's replay only contains movement | Principle 3; S1; S12; 3.5 Arming row and the dial and compact rows; 7.1 `HoverGate`; 7.2 `HoverGateTests` arming cases; step 7 stationary cases |
| 7 | serious | Compact states had no hover reaction | **Confirmed** | 3.5 compact hover acknowledgement (2 pt deepen on `detent`, `chevron.down` for notices, 100 ms exit); S8; 2.3 depth notes; 6.2 Reduce Motion form (using `border-dark`, not the finding's `rule-dark`, per finding 14); step 1 snapshots |
| 8 | serious | The buttons were barely more useful than v1, and shipped tools were left out | **Confirmed** in code: the Language picker (`DictationSettingsView.swift` line 97, "Language"), "Clean up dictation" (`cleanup.enabled`), and Paste or Copy as Spoken only as Option alternates (`StatusItemController.swift` lines 148 to 151 and 182 to 183, reading `LastTranscript.rawText`) | Summary 5 and 6; 4.2 slot 4; 4.3 rows `pasteSpoken`, `language`, `cleanup`; 4.6 More (Language first, Cleanup, as Spoken rows, the hub toggle) with why Language is not a fixed slot (32 pt needed, 24 pt free); 4.7 status menu and shortcut slots; 5.4 shortcuts; new 4.8 Usefulness versus v1 |
| 9 | blocking | The dial would show and paste words refused for a password field | **Confirmed** in `DictationController.deliver` (`historyTranscribed`, then `keep(…, cancelled: false)`, before insertion) and `TextInserter.swift` line 201 (`.refused` to `notInserted(.secureField)`); the key-down case is safe (`Hotkeys/DictationMachine.swift` line 193) | 3.3 S10 rules and S11; 4.2 row; 4.3 `paste`, `copy`, `undoAIEdit`; recommended controller change (7.1); 7.2 slot-table case; step 13 device check; R15; Q11 |
| 10 | serious | Same contradiction as 5, recommending compact-only P2 | **Adopted.** Finding 5 recommended keeping the unfold and rewording the rule; finding 10 recommended compact-only. Compact-only was chosen because the unasked 320 × 90 body covers status items and the tab strip, which is the owner's screenshot complaint, and because the rule "rich only on intent" then holds without an exception. P2 stays visible (badged wing, status item attention state, status figure). The alternative is on record as O14 | as finding 5 |
| 11 | serious | Spoken announcements play while the microphone records | **Confirmed**: the capture hub has no echo cancellation (CLAUDE.md), and v1 11.2 had "No microphone input from …" and "Dictation cancelled", which the draft dropped | 6.1 rewritten (silent while the dictation's audio is kept, restored strings, one owner per announcement); 7.1 `NoticeCenter`; step 10 echo check; R16 |
| 12 | serious | Deleted words stay in the notch | **Confirmed** in `DictationsModel.delete(id:)` and `deleteAll()` (they post `.removed(id:)` and `.reloaded` and never touch `LastTranscript`); `.reloaded` also follows retention sweeps (`DictationHistory.swift`), so the check is "is the id still in the store", not "clear on every reload" | 3.3 S10 rules (deletion, and words on hover only within 120 s, O13); 7.1 `RecentDictationsCache` and the controller change; 7.2 hosted deletion test; R15 |
| 13 | serious | Hiding while presenting was undefined, and P0 drew text during a share | **Confirmed** against DESIGN.md line 556 ("ask, then hide; never promise"; forum thread 792152) | 2.7 formula note and presenting row (nothing drawn, P0 included; no farewell frame); C1 limited to timed and relaunch hides; 4.6 and 4.7 (Hide While Presenting as a manual toggle with a shortcut); 5.1 P0 row; 5.3 rule 7; 5.4 rows (automatic hide on by default, manual mode off at launch, since a manual mode on by default would hide Halo permanently); 7.2 test; step 5 Zoom, Meet in Chrome and QuickTime |
| 14 | serious | The Aware edge and Increase Contrast keyline used `rule-dark`, 1.6:1 on black | **Confirmed**: `tokens.json` `rule` says "no contrast duty"; computed on `#000000`: `rule-dark` 1.60:1, `border-dark` 4.34:1, `border-hc-dark` 6.62:1 (WCAG relative luminance) | S1; 2.7 table; 6.1 contrast pairs and Increase Contrast; 6.2 |

Not changed by the audit: the scope (Halo's own notifications and tools only, Q8), the shape family, the springs, and the Touchstone rules.

### Second audit (2026-12-07)

A second independent audit on 2026-12-07 returned 13 findings (1 blocking, 12 serious). All were applied in place the same day. Before applying, each code citation was re-read at `develop` f5c4f01, the audit's probe scripts were read (scratchpad `audit2/si.swift`, `p.swift`, `q.swift`, `sc.swift`; not durable), the badge contrast ratios were recomputed, and the new strings were measured (scratchpad `audit2fix/w.swift`; not durable).

| # | Severity | Finding | Verdict and re-check | What changed (sections) |
|---|---|---|---|---|
| 1 | serious | The right-gap validity test fails on this Mac, so both compact wings are always covered bands; the wing click (step 6), the wing hover acknowledgement and step 5's "read matches within 1 pt" cannot pass, and 2.3's examples come from raw reads | **Confirmed.** `si.swift` reads Halo-like status item frames and the layer-25 owners exactly as described; v1's design.md 4.4 marks the own-item match "unmeasured on 26.x" (review 2) and its spike 16 requires a valid read | 2.1 gap row and the new validity-test paragraph (designed default "both unknown, housing only", the gap spike, the strip test that does not need Halo's item); 2.3 intro and the g < X rule; correction 6; 2.6; 3.5 hover acknowledgement scope; 7.1 `MenuBarGaps`; 7.2 `MenuBarGapsTests` fixtures (all Control Center, own item behind the housing, disagreeing reads); step 5 gap spike and conditional pass; step 6 conditional wing click; R2 |
| 2 | serious | Halo's status item can sit hidden behind the notch, which removes the design's durable homes | **Confirmed** by `si.swift` (x 905 to 943 inside 771 to 956, not visible). Detection uses the frame, not `occlusionState`, because v1 4.4 cites forum thread 836113 on `occlusionState` being unreliable on macOS 27 | Principle 8; 2.7 presenting row and the new "status item behind the housing" block (detection, four fallbacks); S15; 4.1 rule 7; 4.6 More; 5.3 rule 7; 5.4; 7.1 `StatusItemPlacement`; 7.2 `StatusItemPlacementTests`; step 5 crowded bar; R17; O16 |
| 3 | serious | The gap read "before each show" sits on the hotkey path and can exceed the 16.7 ms budget, and reads flip within minutes | **Confirmed** against v1 design.md (revision 2 measurements: 26 ms first call, 15 ms worst of 20) and 6.3's two-frame target | 2.1 recompute list and gap row (off-main reads on v1's triggers, cached, hit test re-run on change); 2.6; 6.3 energy and latency rows; 7.1 `MenuBarGaps`; 7.2 "hotkey path makes no gap read" test; R2 |
| 4 | serious | The hit test runs only on mouse events, so a shape change under a still pointer leaves `ignoresMouseEvents` stale | **Confirmed**: 2.6 flipped only per event; v1 re-samples `NSEvent.mouseLocation` at `IslandHost.swift` lines 613 and 709 | 2.6 event-free re-test at shape commits, settle, `BodyClickGate` and gap refreshes; 3.5 arming row (re-tests never arm); 6.3; 7.2 hit-test test; step 7 stationary clicks |
| 5 | serious | Step 4's screenshot captures a `.none` panel | **Confirmed as untested**: `sc.swift` could not capture (no Screen Recording grant); the crop arithmetic is right | 2.5 sharing row (Debug `.readOnly` under the overlay flag); step 4 (`.readOnly` runs, control assertion, record whether `.none` appears on 26.1) |
| 6 | serious | The compact hover acknowledgement is v1's invisible peek again, and is 0 pt at M = 0, a bare 2 pt for capture, and 1 pt under Reduce Motion | **Confirmed** against S1's own rejection of v1's peek | 2.3 table rows; S8; 3.5 acknowledgement (notice +6 per side, capture T + 6 with an ink lift, the edge when T = H); 6.2 Reduce Motion row; step 1 snapshots; step 3 visibility pass; O15 |
| 7 | serious | An unresolved P2 leaves the notch after 6 s and, under the rate limit, does not come back | **Confirmed**: S1 showed no content and 5.3 rule 6 allowed one show per launch or wake | Summary 1; 2.3 Aware row; S1; S8; 3.5 Aware; 5.1 P2 row and the "stays in the notch" block; 5.3 rule 6; 7.2 `NoticeQueueTests`; step 1; Q14 |
| 8 | serious | A missed P1 cannot be found in the notch, and the dial shows a failed dictation as a normal one | **Confirmed**: S10's meta row was "destination · time" only, and the status figure covered P2 and downloads | S10 rules (outcome meta rows with measured widths); S10 table; 4.5 (unseen P1, ranked between P2 and a download); 5.3 rule 1; 7.2 slot-table and copy-fit cases; step 1 |
| 9 | blocking | The hub cannot tell a password-field dictation from other held ones, so the words reach the shelf after one more dictation or a relaunch | **Confirmed** at `DictationHistory.swift` lines 146 to 155 (`.failed(.notInserted)` to `.held`) and `DictationRecord.swift` lines 12 to 20 (no secure case). Also checked: readers decode with `DictationOutcomeCode(rawValue:)`, so a new value is not a schema change, and three exhaustive switches must gain the case | S10 rules (required `heldSecure`, the hub reads it, legacy `.held` rows treated as possibly secure); S13 rows; 7.1 HaloData and history row; 7.2 store-backed hub test; step 13 case; R15; Q11 recommendation |
| 10 | serious | Without an automatic share signal, the presenting protection is unbound, off at launch and never mentioned | **Confirmed** against DESIGN.md line 556 (a global shortcut with a default, and a one-time hint). The finding's example chord began with ⌃⌥; DESIGN.md forbids colliding with VoiceOver's Control-Option, so the design uses a placeholder chord and makes the rule explicit | 4.6; 4.7 shortcut slots (bound, O17); 5.4 rows, footer and the presenting hint; S10 table; 7.1 DESIGN.md row; step 5 hint check; R18; O17 |
| 11 | serious | Dropping the spoken "Listening" removes a shipped cue from VoiceOver users, and DESIGN.md and the controller are not updated | **Confirmed**: `DictationController.announce` (lines 707 to 724) posts "Listening", muted only by `islandOwnsAnnouncements` (line 214); DESIGN.md lines 573 and 588 | 6.1 (owner decision, route split [L], the adapter owns `announce`, D11 superseded); 5.4 "Announce when listening starts"; 7.1 controller and DESIGN.md rows; 7.2 announcement tests; step 10 headphones route; O18; Q13 |
| 12 | serious | An announcement already playing at the next key-down is recorded | **Confirmed**: 6.1 only stopped new announcements, and step 10 used isolated holds | 6.1 (shorter strings, "Writing" past about 1 s, the key-down interrupt spike and the deferral fallback); 5.3 rule 1; 7.2; step 10 back-to-back holds; R16 with the residual risk; Q13 |
| 13 | serious | The role badge is about the same luminance as the ink-3 mark under it | **Confirmed by recomputation** (WCAG relative luminance): 1.23, 1.10 and 1.39:1 on `#8c928f`; 8.11, 7.31 and 9.20:1 on black; the three filled symbols are non-nil on 26.1 | 3.1 legend; S9 body note; 5.1 role line and the badge block; 6.1 contrast pairs and Differentiate Without Color; step 1; step 12 grayscale recognition |

Not changed by the second audit: the scope (Halo's own notifications and tools only, Q8), the shape family, the springs, the slot table, and the Touchstone rules.

---

## Sources

**Repository** (read 2026-12-07 at `develop` f5c4f01):

- `DESIGN.md`. Sections: Overview, Shapes (radius scale, concentric rule, the xs 2 chamfer), Typography (Martian Mono wdth range), the Floating dictation bar (anatomy, live mark, the fourteen states), Notch island, Controls, Do's and Don'ts, Motion (line 703, "Springs have no overshoot"; line 704, durations), Meeting detail (the hallmark: place first, facts beyond two in the hover), and the Decisions Log (2026-11-30, the hallmark's 14 pt mark).
- `Design/System/tokens.json`: the `island` block and the `gate` values; `mono-meta` (Martian Mono 11, wght 400, wdth 87.5); spacing `xxs` 2 and `xs` 4.
- `openspec/changes/add-notch-island/design.md`: D4, D6, D13, D15, D16, D17; 4.4 menu bar coverage; 11 accessibility; 12 energy; 14 owner decisions 2, 3, 5, 10, 15 and 20; 15 spikes.
- `openspec/changes/add-notch-island/tasks.md`: the unchecked tasks 5.1, 5.4, 5.6, 6.1 to 6.3, 7.2, 7.4 to 7.6, 8.1, 8.4, 8.5, 9.1 to 9.3, 10.3, 11.2, 13.1 to 13.5, 14.1 and 14.2.
- `App/Island/IslandHost.swift` (the panel setup, `hallmarkText()` lines 566 to 569).
- `App/StatusItemController.swift` (the menu items, lines 145 to 157; the `actions` wiring, lines 256 to 270; the engine line, lines 66 to 93).
- `App/ModelDisplayName.swift` ("Parakeet Ultra", "Parakeet TDT v2", "Apple Speech", "S1-mini").
- `App/Dictations/DictationsModel.swift` (`toggleAIEdit(id:)`, line 439).
- `Packages/HaloData/Sources/HaloData/DictationRecord.swift` (`DictationSummary`, lines 23 to 41) and `LocalStore+Dictations.swift` (`dictationSummaries(before:limit:)`, line 104).
- `Packages/HaloPlatform/Sources/HaloPlatform/Dictation/LastTranscript.swift` (`sessionID`).
- `Packages/HaloPlatform/Sources/HaloPlatform/Hotkeys/DictationShortcuts.swift` (defaults ⌃⇧Space, ⌃⌘V and ⌃⌘C; Toggle unbound; lines 185 to 192).
- `Packages/HaloUI/Sources/HaloUI/HallmarkView.swift` (the 20 pt cartouche, 6 pt padding, 14 pt mark, 8 pt gap; `compact` at wdth 75 with no mark).
- `Packages/HaloUI/Sources/HaloUI/Island/*.swift` and `.../FloatingBar/*.swift` (file headers).
- `Packages/HaloUI/Sources/HaloUI/Settings/DictationSettingsView.swift` (the Notch section) and `PrivacySettingsView.swift` ("Keep dictations").

**Sibling notes** (this folder, 2026-12-07): `prior-art.md`, `geometry.md`, `controls.md`, `halo-notifications.md`, `motion.md`, `design-calm.md`, `design-power.md`. The Apple and third-party claims marked [M] were accessed on 2026-12-07 by those notes and were not re-fetched for this synthesis:

- Apple, NSScreen `auxiliaryTopLeftArea` and `safeAreaInsets`: https://developer.apple.com/documentation/appkit/nsscreen/auxiliarytopleftarea-uglc , https://developer.apple.com/documentation/appkit/nsscreen/safeareainsets
- Apple, CAShapeLayer `path`: https://developer.apple.com/documentation/quartzcore/cashapelayer/path . Also the `NSEvent.addGlobalMonitorForEvents`, `NSWindow.StyleMask.nonactivatingPanel`, `NSView.displayLink(target:selector:)`, `NSWorkspace.accessibilityDisplayShouldReduceMotion` and `NSHapticFeedbackPerformer` reference pages.
- Apple HIG, Live Activities: https://developer.apple.com/design/human-interface-guidelines/live-activities ; Notifications: https://developer.apple.com/design/human-interface-guidelines/notifications
- WWDC23 10158 "Animate with springs": https://developer.apple.com/videos/play/wwdc2023/10158/ ; WWDC23 10194 "Design dynamic Live Activities": https://developer.apple.com/videos/play/wwdc2023/10194/
- Apple, Identify your MacBook Pro model: https://support.apple.com/en-us/108052 ; Identify your MacBook Air model: https://support.apple.com/en-us/102869
- W3C, Understanding WCAG 2.2, SC 2.2.1 Timing Adjustable: https://www.w3.org/WAI/WCAG22/Understanding/timing-adjustable.html
- MacRumors, "Apple Brings Dynamic Island to Mac for the First Time", 2026-10-28: https://macrumors.com/2026/10/28/apple-brings-dynamic-island-to-mac/ ; "macOS Tahoe Beta 2 Lets You Add a Menu Bar Background", 2025-06-23: https://www.macrumors.com/2025/06/23/macos-tahoe-beta-2-menu-bar-background/
- DynamicNotchKit (MIT): https://github.com/MrKai77/DynamicNotchKit ; NotchDrop (MIT): https://github.com/Lakr233/NotchDrop ; boring.notch (GPL-3.0; values and behaviour studied only, no code copied): https://github.com/TheBoredTeam/boring.notch
- jQuery hoverIntent: https://briancherne.github.io/jquery-hoverIntent/

**Measured on this Mac, 2026-12-07** [H]:

- `NSScreen` probe (from `design-calm.md` and `design-power.md`, which agree):
  - frame 1728 × 1117, `visibleFrame` top 1083 (M 34), `safeAreaInsets.top` 32;
  - auxiliary areas 771 and 772 wide at y 1085, h 32; scale 2;
  - built-in and main; `hw.model` Mac16,5; macOS 26.1 (25B78).
- SF Symbols: `NSImage(systemSymbolName:)` returned non-nil for every symbol named in both source designs (per those designs). `keyboard.badge.exclamationmark` does not exist and is not used.
- Spring settle times: the analytic critically damped solution, (1 + ωt)e^(−ωt) = 0.05 and 0.005, with ω = 2π / duration (`design-calm.md`).
- String widths, re-run for this synthesis with `NSString.size(withAttributes:)`, the bundled Martian Mono and the system SF Pro. Scripts: `/private/tmp/claude-501/s/934459589149/scratchpad/synth/m.swift` and `n.swift` (scratch, not durable). Results:

  | String and style | Width (pt) |
  |---|---|
  | hallmark text, Martian Mono 11, wdth 87.5: Parakeet Ultra / Parakeet TDT v2 / Apple Speech / with "S1-mini" | 264.6 / 271.7 / 250.3 / 336.1 |
  | the same at wdth 75: Parakeet Ultra / Parakeet TDT v2 / Parakeet TDT v2 · 12.40 s / Apple Speech | 244.2 / 250.8 / 257.4 / 231.0 |
  | the cartouche adds 34 (6 + 14 + 8 + 6) | |
  | chords, Martian Mono 11: ⌃⌘V / ⌃⇧Space / 62% / 00:00 | 20.4 / 49.0 / 21.5 / 35.8 |
  | SF 13 Medium titles: M3 / "Halo can't type into Microsoft Word." / M4 | 212.3 / 224.1 / 229.5 |
  | SF 12 details: "Copied. Allow Figma in System Settings." / "… Microsoft Word …" / "Copied. Allow it in System Settings." / B2 | 227.2 / 280.0 / 200.3 / 198.6 |
  | SF 11 captions: "Paste into Microsoft Word" / "Microphone: MacBook Pro Microphone" / "Change the microphone after this dictation" / "Listening · no text field, saving to Dictations" / "Start dictation, unavailable: speech model is downloading" (rejected, too wide) | 135.8 / 203.1 / 224.9 / 229.8 / 301.4 |

- ASCII sketches rasterised from the silhouette by `sk.py`, at 4 pt per column and 8 pt per row.

**Added for the audit revision** (read or measured 2026-12-07, `develop` f5c4f01):

- `Packages/HaloPlatform/Sources/HaloPlatform/Dictation/DictationController.swift` (`deliver`: `historyTranscribed` then `keep`, about lines 1013 to 1023); `Insertion/TextInserter.swift` (line 201, `.refused`); `Hotkeys/DictationMachine.swift` (line 193, `secureFieldDetected`); `Dictation/LastTranscript.swift` (`text`, `rawText`, `sessionID`); `Hotkeys/KeyEventTap.swift` (`.listenOnly`); `PermissionRegime.swift` (the three regimes and their typing lists); `Cleanup/CleanupSettings.swift` (`cleanup.enabled`, default on).
- `App/Dictations/DictationsModel.swift` (`delete(id:)` and `deleteAll()`, lines 398 to 436); `App/Dictations/DictationHistory.swift` (`DictationHistoryChange`: `.removed(id:)`, `.reloaded`, which also follows retention); `App/StatusItemController.swift` (the as-spoken alternates, lines 125 to 127, 148 to 151 and 182 to 183).
- `Packages/HaloUI/Sources/HaloUI/Settings/DictationSettingsView.swift` (line 97, the Language picker) and `DictationSettingsViewState.swift` ("Language", "Clean up dictation"); `Packages/HaloUI/Tests/HaloUITests/IslandMaskProofTests.swift` (lines 33 to 35, the `CARenderer` fallback).
- `Scripts/lint-guards.sh` (guard 10 `inputSafety`, lines 110 to 115, rejecting `.defaultTap`); `Design/System/tokens.json` (`rule`, `border`, `island-hull`, `contrastTests`); `DESIGN.md` line 556 (screen sharing) and line 730 (its Decisions Log row); `openspec/changes/add-notch-island/design.md` (D16; 4.4 (a) and its validity rule; 11's announcement strings) and `tasks.md` (8.5, 13.5).
- This Mac: status item bounds by `CGWindowListCopyWindowInfo` at layer 25 (right gap 57 pt at one read, no on-screen layer-25 windows on three later reads; the audit's read was 25 pt); `NSImage(systemSymbolName:)` non-nil for `text.quote`, `chevron.down` and `arrow.up.forward.app`; contrast ratios computed with the WCAG 2.x relative-luminance formula.
- Apple, `CALayer.render(in:)`: https://developer.apple.com/documentation/quartzcore/calayer/render(in:) (the note that layers with a mask are not rendered). Cited from the audit; a re-fetch on 2026-12-07 was blocked from this session, so it is [M].
- Apple, `CGEvent.tapCreate(tap:place:options:eventsOfInterest:callback:userInfo:)`: https://developer.apple.com/documentation/coregraphics/cgevent/tapcreate(tap:place:options:eventsofinterest:callback:userinfo:) (not re-fetched; the per-regime grants in 4.7 are [M] until task 8.5).
- Apple Developer Forums thread 792152 (no public API to prevent screen capture), as cited by DESIGN.md: https://developer.apple.com/forums/thread/792152

**Added for the second audit revision** (read or measured 2026-12-07, `develop` f5c4f01):

- `App/Dictations/DictationHistory.swift` (`outcomeCode`, lines 146 to 155); `Packages/HaloData/Sources/HaloData/DictationRecord.swift` (`DictationOutcomeCode`, lines 12 to 20); `Packages/HaloData/Sources/HaloData/LocalStore+Dictations.swift` (`DictationOutcomeCode(rawValue:)` at lines 164 and 759); `App/Dictations/DictationsModel.swift` (`outcome`, line 599); `Packages/HaloUI/Sources/HaloUI/Dictations/DictationsViewState.swift` (lines 497 and 652).
- `Packages/HaloPlatform/Sources/HaloPlatform/Dictation/DictationController.swift` (`islandOwnsAnnouncements`, line 214; `announce`, lines 707 to 724, "Listening"); `App/Island/IslandHost.swift` (`NSEvent.mouseLocation` re-samples, lines 613 and 709).
- `DESIGN.md` line 556 (screen sharing: a global shortcut with a default, the one-time hint, no collision with VoiceOver's Control-Option), line 573 (the bar's "VoiceOver still announces "Listening"") and line 588 (Accessibility); `Design/System/tokens.json` (`warning`, `error`, `info`, `ink-3`, `island-hull` dark values).
- `openspec/changes/add-notch-island/design.md`: 4.4 (a) validity test and its review 2 note ("unmeasured on 26.x"), D8, spike 16, the revision 2 measurements (`CGWindowListCopyWindowInfo` 26 ms first call, 15 ms worst of 20), and its citation of Apple Developer Forums thread 836113 on `occlusionState` for status items on macOS 27 (not re-fetched; [M]).
- This Mac, from the second audit's probes (scratchpad `audit2/`, not durable): 15 layer-25 windows all owned by Control Center (pid 754); no CG window for a test process's status item; a new status item at x 905 to 943 (911 to 943 at length 16), not visible; layer-25 reads flipping between 15 windows and none within minutes; `screencapture` unavailable without the Screen Recording grant.
- This Mac, for this revision (scratchpad `audit2fix/w.swift`, not durable): SF 11 widths of the outcome meta rows, "Password field · 14:02", the presenting hint and the hidden-status-item line (5.2 and 3.3 cite them); `NSImage(systemSymbolName:)` non-nil for `info.circle.fill`, `exclamationmark.triangle.fill` and `xmark.octagon.fill`; badge contrast ratios with the WCAG 2.x relative-luminance formula.
- Apple, `CGEventSource.secondsSinceLastEventType(_:eventType:)`: https://developer.apple.com/documentation/coregraphics/cgeventsource/secondssincelasteventtype(_:eventtype:) (not fetched today; its permission needs are Q14 [L]).
