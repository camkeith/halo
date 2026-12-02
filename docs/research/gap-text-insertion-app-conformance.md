# Gap: text insertion and AX context read across real apps (Halo)

Date: 2026-12-01. Machine: Apple M4 Max, macOS 26.1 (25B78), full Accessibility and PostEvent grant for the test process. All numbers below are **measured on this Mac unless marked otherwise**. About 1,000 insertion trials were run across 9 web editor frameworks in 3 engines, a native AppKit harness and 7 real apps. Evidence, scripts and raw JSONL are in `/private/tmp/claude-501/-Users-cameronkeith--paradev-projects-notwsprflow/a7855bd6-8353-4468-90d0-3370ca59e796/scratchpad/bench/gap-text-insertion-app-conformance/` (section 13 lists them).

Confidence tags: **[H]** measured here or read in primary source code, **[M]** measured on a close proxy or documented by one primary source, **[L]** secondary or inferred.

---

## TL;DR

1. **Clipboard paste is the only path that worked everywhere we tested** (native AppKit, WebKit, Chromium, Electron 45, Catalyst, Terminal.app, Ghostty, Microsoft Word, Cursor). HID-tap and `CGEventPostToPid` Cmd+V were indistinguishable when the target was frontmost: 100% landed in every web editor framework in Safari 26.1, Brave (Chromium 158) and Electron 45.3.2 (270 of 270 paste trials across 27 engine-by-editor cells), plus TextEdit 6/6, Word 6/6, Cursor 4/4, Catalyst 2/2, Terminal 6/6, Ghostty 4/4 **[H]**.
2. **AX `kAXSelectedTextAttribute` write is a no-op in every web context and returns success anyway.** 0 of 135 in Safari, Brave and Electron (textarea, input, contenteditable, CodeMirror 6, ProseMirror, Quill, Lexical, Slate, Monaco), 0/2 in Cursor and 0/3 in Word, always with `AXError` 0. It works only in native AppKit text views (15/15 in the harness, 3/3 TextEdit) where it lands in 1 to 8 ms. Catalyst and terminal fields report it as not settable **[H]**. A write may only be trusted after a read-back.
3. **AX read-back inside 150 ms works for most targets, so the Strike is feasible, but not universally.** With paste, the text was readable through AX in 280 of 280 trials where the element exposes text; median 45 ms including 24 to 32 ms of keystroke pacing, worst 120 ms (first, cold trial). With the chord posted off the main thread, read-back was 19 to 66 ms **[H]**. **Read-back is impossible** in Monaco under Chromium (VS Code, Cursor, github.dev in Chrome), in Word (focused element is an `AXSplitGroup`), and by the research in Google Docs without its screen-reader mode **[H for the first two, M for Docs]**. The Strike needs a third, honest "landed, unverified" state.
4. **Electron and Chrome: never use `AXManualAccessibility` on the hotkey path.** Electron (and Chromium for `AXEnhancedUserInterface`) applies those flags only after a **2-second debounce** that restarts on every request (Electron source, measured 2,004 to 2,020 ms). Simply **reading the app element's `AXRole`** turns on Chromium's native-API accessibility mode, and the focused text element, its value, selection and text before the caret were readable **12 ms (Electron 45), 26 ms (Cursor, Electron 43) and 28 ms (Brave)** later **[H]**. Brave rejects `AXManualAccessibility` (-25205) **[H]**.
5. **The lazy-promise receipt is not a delivery signal.** Only the first read of a promised item ever calls the provider. With a simulated clipboard manager reading first, the single receipt arrived at 6 to 13 ms (before the target read), and the target's own read was never reported, in 8 of 8 trials. This confirms Handy PR #2514's claim and the Alfred log in Handy #502 **[H]**. Restoring the clipboard 5 ms after the chord pasted the *old* clipboard in 6/6 trials, 15 ms in 3/6, 30 ms in 2/6: Handy #502 reproduced on demand **[H]**. Restore only after AX read-back succeeds, or after a long fixed delay (1 s minimum) when read-back is impossible.
6. **Never hard-code keycode 9 for Cmd+V.** Resolving "v" with `UCKeyTranslate` *with the Cmd modifier* on the current layout gives 47 on Dvorak (keycode 9 is Cmd+K: Slack's channel switcher, Terminal's clear screen; Handy #1904, VoiceInk #552), **8 on Turkish F (keycode 9 there is Cmd+C, which would overwrite the clipboard)**, and 9 on QWERTY, AZERTY, QWERTZ, Colemak, Dvorak-QWERTY Cmd, Russian, Ukrainian, Greek, Hebrew, Arabic and Thai. A resolver that looks up "v" *without* Cmd finds nothing on non-Latin layouts **[H for the translation table, M for delivery: live layout switching was not run]**.
7. **Secure Event Input does not protect password fields from Halo, and it is a poor guard signal.** Synthetic paste and Unicode typing both landed in an `NSSecureTextField` (8/8) while Secure Event Input was on; only the AX write was refused. Meanwhile a *background* Brave kept Secure Event Input on (and the IORegistry still named Brave) after its password field lost focus, while a Safari field was focused **[H]**. Halo's rule should be "refuse when the focused element's subrole is `AXSecureTextField`", and Secure Event Input should only change the copy in the HUD, not block insertion into non-secure fields.
8. **Terminals: paste only, never type, never press Return.** Terminal.app wrapped pastes in `ESC[200~ ... ESC[201~` (bracketed paste) with LF converted to CR whenever the app enabled it, and sent raw CRs when it did not. Unicode typing sent raw LFs, which executed the accumulated command line in Ghostty 1.4.0 + zsh **[H]**. AX write is not settable in Terminal or Ghostty; their buffer is readable through `AXValue`, so read-back is possible by tail match **[H]**.
9. **Unicode typing is a fallback with holes.** It landed in 17 of 18 engine-by-editor cells, but **ProseMirror in Safari kept only the first character of each multi-character event** ("Hf " for a 44-character sentence), and with one character per event it corrupted the emoji to U+F680 **[H]**. With simulated IME marked text present, typing inserted nothing (0/2) while paste and AX write committed the raw composition ("ni") in front of the transcript (2/2 each) **[L/M: simulated marked text, real Pinyin/Kotoeri not run]**.
10. **Background delivery is native-only.** If the user switches apps before insertion, a background AppKit app accepted an AX write (2/2) and pid-posted Unicode typing (2/2) but ignored a pid-posted Cmd+V (0/2); a background Electron app exposed no focused element and accepted nothing (0/8) **[H]**. Halo must re-activate the original window before pasting, or hold the text.
11. **Two engineering traps found in the bench itself:** (a) a synchronous AX read of the target while Halo's main thread also serves the pasteboard promise **deadlocked both for about 4.5 s** (the target blocks in its paste waiting for Halo; Halo blocks in AX waiting for the target) **[H]**; (b) `AXUIElementSetMessagingTimeout` on the app element does not cover child elements; set it on the system-wide element to make it the process default **[H]**.
12. **Not measured here** (no install, no account, or a write would touch the user's data): Slack, Discord, Notion, Linear, Obsidian, Arc, Gmail, Google Docs, Messages, Notes, Mail, Pages, Outlook, iTerm2, Warp, JetBrains, Zoom chat, real CJK IMEs, live layout switching, and **everything on macOS 27.3** (no VM or IPSW on this machine). Section 4 maps each to the measured proxy (same Electron version and editor framework where known) and states the residual risk; section 11 is the remaining spike list.

---

## 1. What was measured and how

### 1.1 Rig

- **Insertion bench** (`bench/insbench.swift`, Swift 6.2, about 300 lines): per trial it seeds a sentinel on the clipboard, does the single "hotkey" context read, inserts by one method, then polls every 3 ms for up to 700 ms: AX read-back (value contains the text, or the string before the caret equals it, or the character count grew by the text length) and an independent ground truth. It records receipts from an `NSPasteboardItemDataProvider`, restores the clipboard at a configurable delay, and checks whether the target pasted the sentinel instead. Methods: `hidpaste` (Cmd+V at `.cghidEventTap`), `pidpaste` (`CGEvent.postToPid`), `axwrite` (`kAXSelectedTextAttribute`), `type` and `typepid` (`keyboardSetUnicodeString`, 20 UTF-16 units per event, surrogate pairs kept whole). Event source `.privateState`, explicit flags, 8 ms between chord events.
- **Test text**: `Halo check <nonce>: café, déjà vu 42% done 🚀.` (44 UTF-16 units, accents and an astral emoji, unique per trial). Terminals used a two-line string with a trailing newline.
- **Ground truth**: a local page (`web/index.html`) with textarea, input, password, plain contenteditable, CodeMirror 6.0.2, ProseMirror (view 1.44.0), Quill 2.0.3, Lexical 0.53.0, Slate 0.147.7 (React 19.3.1) and Monaco 0.58.0. Each editor reports its own model text to a local server, which also delivers focus and clear commands. The same page ran in **Safari 26.1**, **Brave 1.100.59** (bundle version 158.1.100.59, isolated profile) and **Electron 45.3.2** (Chrome 156.0.8078.100, the exact Electron that Slack 4.53.292 ships). A native AppKit harness (`native/harness.swift`) provides rich and plain `NSTextView`, `NSTextField` and `NSSecureTextField`.
- **Real apps**: TextEdit (scratch RTF), Microsoft Word 16.115.2 (scratch .docx, verified by `textutil` after save), Cursor.app (Electron 43.8.9, scratch .md, verified after save), Stocks (a Catalyst app, search field), Terminal.app and Ghostty 1.4.0 (a raw tty byte logger that executes nothing, plus one plain zsh window).
- **Clipboard manager simulator** (`bench/cmsim.swift`): `honor` mode copies Maccy 2.8.0's logic (types-only check for the three nspasteboard.org markers, no data read; poll 0.5 s, Maccy's default) and `readfirst` mode reads the string first, matching the Alfred trace in Handy #502.
- **Probes**: `axready` (AX tree readiness after each Electron/Chromium enable method, lengths only, no content), `secure` (Secure Event Input and holder PID from the IORegistry), `layouts` (`UCKeyTranslate` table), `micusers` (CoreAudio process objects with running input).

Trial counts: 5 per cell for the web matrix (3 engines x 9 editors x 5 methods = 675), 5 per cell for the native harness (75), 2 to 3 per cell for real apps, plus about 150 targeted trials (receipts, restore race, secure fields, marked text, chunk size, background delivery). The user's clipboard was snapshotted before and restored after (it was empty).

### 1.2 Limits of this evidence

- **macOS 26.1 only, full grant only.** The 27.3 regimes (Choose Apps, Ask First, the transparency indicator) could not be run: no VM tooling (tart, UTM) or 27.3 IPSW is on this machine. Section 9 says what transfers.
- **Proxies.** For apps not installed, or where typing would have written into the user's real Slack, Notion, Linear, Messages, Mail or Notes data, the bench used the same engine and editor framework. Proxies match the engine version exactly for Slack (Electron 45.3.2) and closely for the others (section 4). App-level customizations (Slack's keyboard handlers, Notion's block model) can still differ **[M]**.
- **No live keyboard-layout or IME switching**, because enabling an input source rewrites `com.apple.HIToolbox` preferences outside the scratch area. The layout results are a translation table; the IME result uses programmatic marked text. A ready-to-run spike is in section 11.
- **Timing bias.** In the large matrix the chord was posted on the main thread with 8 ms sleeps, so read-back and receipt times include 24 to 32 ms of pacing. Corrected runs (chord on a background queue) are reported where they matter.
- **Lexical's ground-truth hook failed** in the page (its text never reached the server), so Lexical success is judged by AX read-back only. AX showed every inserted string in Safari, Brave and Electron **[M]**.

---

## 2. Results by insertion method (web engines and native)

Landed = ground truth saw the text exactly once (or, for Lexical, AX read-back saw it). Read-back = AX value or caret neighbourhood showed it; median ms from the start of insertion. 5 trials per cell; both paste variants pooled for the read-back column (10 trials).

| Engine / editor | HID paste | pid paste | AX write | Typing (HID) | Typing (pid) | Read-back after paste (median, n) | Read-back after typing |
|---|---|---|---|---|---|---|---|
| AppKit rich `NSTextView` | 5/5 | 5/5 | 5/5 | 5/5 | 5/5 | 41 ms (10/10) | 22 ms (10/10) |
| AppKit plain `NSTextView` | 5/5 | 5/5 | 5/5 | 5/5 | 5/5 | 41 ms (10/10) | 20 ms |
| AppKit `NSTextField` | 5/5 | 5/5 | 5/5 | 5/5 | 5/5 | 42 ms (10/10) | 23 ms |
| Safari textarea / input / contenteditable | 15/15 | 15/15 | **0/15** | 15/15 | 15/15 | 44 to 46 ms (30/30) | 23 to 38 ms |
| Safari CodeMirror 6 / Quill / Slate / Lexical | 20/20 | 20/20 | **0/20** | 20/20 | 20/20 | 43 to 46 ms (40/40) | 17 to 41 ms |
| Safari **ProseMirror** | 5/5 | 5/5 | **0/5** | **0/5** | **0/5** | 43 ms (10/10) | none |
| Safari Monaco | 5/5 | 5/5 | **0/5** | 5/5 | 5/5 | 46 ms (10/10) | 30 ms |
| Brave (Chromium 158), all 8 non-Monaco editors | 40/40 | 40/40 | **0/40** | 40/40 | 40/40 | 46 to 47 ms (80/80) | 23 to 27 ms |
| Brave Monaco | 5/5 | 5/5 | **0/5** | 5/5 | 5/5 | **none (0/10)** | **none** |
| Electron 45.3.2, all 8 non-Monaco editors | 40/40 | 40/40 | **0/40** | 40/40 | 40/40 | 40 to 42 ms (80/80) | 22 to 26 ms |
| Electron Monaco | 5/5 | 5/5 | **0/5** | 5/5 | 5/5 | **none (0/10)** | **none** |

Notes:

- Every failed AX write returned `kAXErrorSuccess` and `AXIsAttributeSettable` = true for `kAXSelectedTextAttribute`. The success code is meaningless in web content **[H]**. This upgrades 07 section 5.1's "often return success but insert nothing" from Medium to High and extends it to plain `<textarea>` and `<input>`.
- In the raw ground-truth data, 3 of 675 web trials (Brave contenteditable typing, Brave ProseMirror pid paste and typing, one each) showed a transient lost update. AX read-back showed the text in all three, so they are counted as landed. They were caused by out-of-order report requests in the page, fixed later with sequence numbers.
- Worst paste read-back over the 280 readable paste trials: 120 ms (Safari textarea, first trial after activation). 95th percentile 56 ms **[H]**.
- Context read at hotkey (focused window title, focused element role and subrole, selected range, up to 500 characters before the caret via `kAXStringForRangeParameterizedAttribute`, value, settable check) succeeded in 134 of 135 web paste trials and all native ones. One Safari textarea trial lost the before-caret string. Warm cost: median 0.6 ms, 95th percentile 1.2 ms, maximum 2.2 ms. The **first** AX round trip from a fresh client process to an app cost 17 to 38 ms (Word, TextEdit, Cursor, Terminal, Ghostty) **[H]**. Halo should touch the frontmost app's element on `didActivateApplicationNotification` so the hotkey read is always warm.

### 2.1 Corrected latency (chord posted off the main thread, no clipboard manager)

| Target | Receipt (target read the pasteboard) | AX read-back | Ground truth |
|---|---|---|---|
| AppKit plain text view, 4 trials | 60, 24, 20, 16 ms | 64, 31, 29, 19 ms | 68, 54, 32, 23 ms |
| Brave textarea, 4 trials | 51, 21, 25, 24 ms | 66, 36, 36, 43 ms | 63, 33, 41, 39 ms |
| TextEdit (rich), 3 trials (main-thread chord) | 29, 19, 17 ms | 63, 22, 19 ms | file check after save: 15/15 strings |
| Stocks search field (Catalyst) | 27 ms (HID), 21 ms (pid) | 54 ms; 32 ms by character count | n/a |

The first trial after activating a target is consistently 2x to 3x slower. A 150 ms read-back budget leaves at least 2x headroom on this machine for every target that exposes its text **[H]**; slower Macs and loaded systems are unmeasured.

---

## 3. Results in real apps

| App (version) | HID paste | pid paste | AX write | Typing | AX read-back | Context read | Notes |
|---|---|---|---|---|---|---|---|
| TextEdit 26.1, RTF | 3/3 | 3/3 | 3/3 (8 ms) | 6/6 | 15/15, 8 to 63 ms | role `AXTextArea`, before-caret 500 chars | All 15 strings in the saved file **[H]** |
| Microsoft Word 16.115.2 | 3/3 | 3/3 | 0/3 | 6/6 | **none**: focused element is `AXSplitGroup`, no value | window title only | Word added a space before each pasted string ("🚀. Halo"); typed strings got none. Halo's smart spacing must not add a second one after a Word paste **[H]** |
| Cursor.app (bundle `com.todesktop.230313mzl4w4u92`, Electron 43.8.9) | 2/2 | 2/2 | 0/2 | 2/2 | **none**: Monaco's hidden `AXTextArea` has an empty value, even 4 s after `AXManualAccessibility` | role `AXTextArea`, selection 0,0 | Verified in the saved file: exactly 6 strings, from paste and typing only **[H]** |
| Stocks (Catalyst, `/System/iOSSupport`) | 1/1 | 1/1 | not settable | 2/2 (HID, pid) | 54 ms (paste), 15 ms (typing) | role `AXTextField` / `AXSearchField` | `AXFocused = true` via AX did not move focus; a click did **[H]** |
| Terminal.app 26.1 | 4/4 bracketed, 2/2 raw | 2/2 | not settable | 2/2 (raw LF) | buffer readable (`AXTextArea`, 500 chars before caret) | title readable | See section 6 **[H]** |
| Ghostty 1.4.0 | 2/2 | 2/2 | not settable | 2/2 (raw LF, executed) | buffer readable; `kAXStringForRange` unsupported (before-caret empty) | title readable | See section 6 **[H]** |
| Claude.app (Electron 45.3.3), Paradev (Electron 44.10.0) | not written | | | | | Claude: focused `AXWebArea` (no field); Paradev: `AXTextField` | Read-only probes of lengths, after activation **[H]** |

---

## 4. Per-app capability table (the ~25 apps) and recommended default path

"Proxy" means the measured stand-in. Success rates are from sections 2 and 3. **Default** is the first method Halo should try; the fallback order is in section 8.

| App | Class | Evidence | Paste | AX write | Typing | Read-back for the Strike | Context read at hotkey | Default | Confidence |
|---|---|---|---|---|---|---|---|---|---|
| Slack 4.53.292 | Electron 45.3.2, rich composer (Quill-derived per Slack's engineering posts [L]) | Proxy: Electron 45.3.2 + Quill, contenteditable | 20/20 | 0/10 | 20/20 | Yes, ~41 ms | Yes after `AXRole` read | Paste | M |
| Discord | Electron, Slate editor [L] | Proxy: Electron 45 + Slate | 10/10 | 0/5 | 10/10 | Yes | Yes after `AXRole` read | Paste | M/L (Discord's Electron version unknown) |
| Notion 7.33.0 | Electron 43.6.0, custom contenteditable blocks | Proxy: Electron 45 contenteditable | 10/10 | 0/5 | 10/10 | Yes for a plain contenteditable; Notion's block DOM untested | Yes after `AXRole` read | Paste | M/L |
| Linear 1.32.8 | Electron 44.9.1, ProseMirror (Tiptap) [L] | Proxy: Electron 45 + ProseMirror | 10/10 | 0/5 | 10/10 | Yes | Yes | Paste | M |
| VS Code, Cursor 3.32.24 | Electron + Monaco | **Direct (Cursor)** + Electron/Brave Monaco | 4/4 + 20/20 | 0/2 + 0/10 | 2/2 + 20/20 | **No** (Monaco value hidden unless VS Code's own screen-reader mode is on) | Role and selection only; no text before caret | Paste; Strike shows "landed, unverified" | H |
| Obsidian 1.8.10 | Electron 34.2.0, CodeMirror 6 | Proxy: Electron 45 + CM6 (newer Electron) | 10/10 | 0/5 | 10/10 | Yes | Yes (the role trigger exists since Electron PR #37122, 2023) | Paste | M |
| Chrome, Arc, Brave, Edge | Chromium | **Direct (Brave)** | 90/90 | 0/45 | 90/90 | Yes except Monaco | Yes after `AXRole` read; nothing before it | Paste | H (Brave), M (Chrome, Arc: same engine) |
| Safari 26.1 | WebKit | **Direct** | 90/90 | 0/45 | 80/90 (ProseMirror 0/10) | Yes, including Monaco | Yes, no flag needed | Paste | H |
| Gmail compose | contenteditable in Chromium or Safari | Proxy: contenteditable | 20/20 | 0/10 | 20/20 | Yes | Yes | Paste | M |
| Google Docs | Canvas rendering (since 2021) with a hidden text-event target | Not run (needs an account) | Expected to work (paste is Docs' supported path; Wispr markets Docs support) | Expected no-op | Expected to work, slow | **No** unless the user turns on Docs' screen reader support (Cmd+Option+Z); Docs exposes text through a side DOM only then | Title only | Paste; Strike "unverified" | L/M |
| GitHub comments, CodeMirror file editor, github.dev Monaco | textarea, CM6, Monaco in a browser | Proxy: all three, in Safari and Brave | 60/60 | 0/30 | 60/60 | Yes, except Monaco in Chromium | Yes | Paste | M/H |
| Messages | Catalyst | Proxy: Stocks search field | 2/2 | not settable | 2/2 | Yes | Yes | Paste (never auto-Return) | M |
| Notes | AppKit text view | Proxy: native `NSTextView` | 10/10 | 5/5 | 10/10 | Yes | Yes | AX write with read-back, then paste | M |
| Mail compose | WebKit editor inside AppKit (per Mail's architecture [L]) | Proxy: Safari contenteditable | 10/10 | 0/5 | 10/10 | Yes | Yes | Paste | M/L |
| Pages | Apple's own text engine | Not run | Expected to work | Unknown | Expected | Unknown | Unknown | Paste until measured | L |
| Microsoft Word 16.115.2 | Custom (non-TextKit) | **Direct** | 6/6 | 0/3 | 6/6 | **No** at the focused element | Window title only | Paste; Strike "unverified"; skip Halo's leading space | H |
| Outlook | Not installed | Not run | Expected to work | Unknown | Expected | Unknown | Unknown | Paste | L |
| Terminal.app 26.1 | Terminal | **Direct** | 6/6 | not settable | works but sends raw LF | By tail match of `AXValue` | Yes (500 chars) | Paste, trailing newline stripped | H |
| iTerm2 | Terminal | Not installed | Expected (supports bracketed paste) | n/a | dangerous | Unknown | Unknown | Paste, trailing newline stripped | L/M |
| Ghostty 1.4.0 | Terminal | **Direct** | 4/4 | not settable | executed commands | By tail match | Title; no before-caret range | Paste, trailing newline stripped | H |
| Warp | Terminal with a custom GPU editor | Not installed | Expected | n/a | dangerous | Unknown, likely none | Unknown | Paste | L |
| JetBrains IDEs | Java Swing via the JetBrains Runtime AX bridge | Not installed; OpenJDK's bridge implements `setAccessibilitySelectedText` through `CAccessibleText.setSelectedText` | Expected | Possible but unproven | Expected | Unknown | Unknown | Paste | L |
| Catalyst apps | UIKit on macOS | **Direct (Stocks)** | 2/2 | not settable | 2/2 | Yes | Yes | Paste | H for Stocks |
| Zoom 7.1.9 chat | Not run (needs a meeting) | | | | | | | Paste | L |
| Password fields (any) | Secure | **Direct** (AppKit, Brave, Safari) | lands (4/4) | refused | lands (4/4) | must not read | subrole `AXSecureTextField` visible | **Refuse by policy** | H |

### 4.1 Recommended default path per app class

| Class | Default | Read-back | Fallbacks (in order) | Never |
|---|---|---|---|---|
| Native AppKit/TextKit (TextEdit, Notes, Xcode editors, Mail's plain fields) | AX `kAXSelectedTextAttribute` write, only if settable and not secure | Character-count delta and caret neighbourhood, at once | Paste; Unicode typing | Trust the write's return code |
| WebKit (Safari, Mail compose, WKWebView apps) | Paste | AX value, 20 to 60 ms | Unicode typing, except ProseMirror-family editors (use one character per event without astral characters, or give up) | AX write |
| Chromium and Electron (Chrome, Arc, Slack, Discord, Notion, Linear, Obsidian) | Paste, after reading `AXRole` at activation | AX value | Unicode typing | AX write; `AXManualAccessibility` at hotkey time |
| Monaco hosts (VS Code, Cursor, github.dev in Chromium) | Paste | None: show "landed, unverified" | Unicode typing | AX write; promising verification |
| Word, Google Docs, canvas apps | Paste | None (unless Docs screen-reader mode) | Unicode typing | Adding a leading space after a Word paste |
| Catalyst | Paste | AX value | Unicode typing | AX write (not settable) |
| Terminals | Paste with trailing newlines stripped | Tail match of `AXValue` | Clipboard plus HUD ("press Cmd+V") | Unicode typing of newlines; posting Return |
| Secure field focused | Do not insert; copy plus HUD | n/a | n/a | Any method (the OS does not stop them) |
| IME composing (marked text) or an input-mode source active | Paste | as class | Clipboard plus HUD | Unicode typing |

---

## 5. Clipboard paste: receipts, restore, clipboard managers, layouts

### 5.1 Receipts are first-read-only

- One callback per promised item, ever. With no reader other than the target, the callback came 16 to 60 ms after the chord started (the target's read). With the `readfirst` simulator polling every 10 ms, the callback came at 6 to 13 ms (the manager's read, before the target saw Cmd+V), and the target, which still pasted correctly in 8/8 trials, never produced a second callback. With 100 ms polling the manager's read landed at 4 to 45 ms, overlapping the target's 15 to 25 ms, so even "count only reads after the chord" (Handy's rule) cannot tell them apart **[H]**.
- This matches Handy PR #2514 (open, 2026-11-15): "on macOS only the first read is ever reported", and the Alfred trace in Handy #502 (2026-09-16): "Alfred read the new clipboard value 116 ms later. Handy treated that read as confirmation". #502 (opened 2025-12-30) is still open with 94 comments, including Raycast users on macOS 26.4 (2026-11-13) **[H]**.
- **Maccy 2.8.0 (MIT, 2026-10-26) never triggers the promise when the item carries any of the three markers**: `checkForChangesInPasteboard` returns on `shouldIgnore(Set(pasteboard.types))` before reading data, and polls every 0.5 s by default (`clipboardCheckInterval`) **[H, source]**. The `honor` simulator reproduced this: receipts were the target's. Raycast documents that "concealed" copies are not recorded, with the old "transient" option deprecated in its v1.59.0 API **[M, vendor docs]**. Alfred has "Ignore Concealed" and "Ignore Auto Generated" options per forum and user reports, but the #502 trace shows it read the data, so either the option was off or it reads before filtering **[L/M]**.

**Design consequence.** Keep the lazy promise only as a diagnostic. Never let a receipt release the clipboard restore. Restore after AX read-back succeeds (most targets, section 4), else after a fixed delay of at least 1 s from the chord (Handy PR #2514's new default), always guarded by `changeCount`.

### 5.2 The restore race (Handy #502) reproduced

| Restore delay after the chord began | Native harness | Brave textarea | Pasted the old clipboard |
|---|---|---|---|
| 5 ms | 0/3 correct | 0/3 correct | 6/6 |
| 15 ms | 2/3 correct | 1/3 correct | 3/6 |
| 30 ms | 2/3 correct | 2/3 correct | 2/6 |
| 500 ms (matrix default) | 300/300 correct across all matrix paste trials | | 0 |

(Eager pasteboard write, no clipboard manager, idle M4 Max.) Under load the window grows; Handy's users hit it at 60 ms and 150 ms delays **[H for the table, H for the user reports]**.

### 5.3 Markers to write

`org.nspasteboard.TransientType`, `org.nspasteboard.ConcealedType`, `org.nspasteboard.AutoGeneratedType` (Handy writes all three; VoiceInk omits Concealed), plus `org.nspasteboard.source` with Halo's bundle ID. Apple's macOS 26 clipboard history reportedly skips marked items (Apple developer forum thread 794798) **[M]**.

### 5.4 Keycode for Cmd+V by layout (`UCKeyTranslate`, Cmd held)

| Layout (input source ID) | Keycode 9 types | Keycode 9 with Cmd gives | Keycode for "v" with Cmd |
|---|---|---|---|
| US, ABC, Colemak, Dvorak-Left, French (AZERTY), French-PC, Belgian, German | v | v | 9 |
| Dvorak | k | **k (Cmd+K)** | **47** |
| Dvorak-QWERTY Cmd | k | v | 9 |
| **Turkish (F layout)** | c | **c (Cmd+C)** | **8** |
| Russian, RussianWin, Russian-Phonetic, Ukrainian, Greek, Hebrew, Arabic, Thai | м, в, ω, ה, د, อ | v | 9 (no key types "v" without Cmd) |

Source: `bench/layouts.txt`, generated on this Mac **[H]**. Field reports agree for Dvorak (Handy #1904, 2026-08-13, "Cmd+K ... in Slack that opens the channel switcher"; VoiceInk #552, Terminal "clears the screen"; Neo2 also broken) **[H]**. Wispr documents Dvorak-QWERTY Cmd support and says "pasting follows whichever keyboard layout is active" **[M, vendor]**.

**Rule:** resolve "v" with `UCKeyTranslate(..., modifierKeyState: cmdKey >> 8, ...)` on `TISCopyCurrentKeyboardLayoutInputSource()` (fall back to `TISCopyCurrentASCIICapableKeyboardLayoutInputSource()` when an input method has no layout data), cache it, refresh on `kTISNotifySelectedKeyboardInputSourceChanged` (FluidVoice, GPL, ships a live test of exactly this cache; study only). If no keycode maps to "v", fall back to AX write or typing, and never post keycode 9 blindly. The Turkish F case is new: a blind keycode 9 would *copy* the user's selection over the transcript.

---

## 6. Terminals

| | Terminal.app 26.1 (app enabled bracketed paste) | Terminal.app (not enabled) | Ghostty 1.4.0 (zsh) |
|---|---|---|---|
| Cmd+V payload | `ESC[200~echo halo … 🚀\rsecond line\rESC[201~` (4/4) | `echo halo … 🚀\rsecond line\r` (2/2: each CR would run a line) | Bracketed; zsh held the pasted lines unexecuted |
| Unicode typing payload | `echo halo … café`, ` 🚀\nsecond line\n` (raw LF) | same | The typed LF **executed** the whole accumulated buffer (5 commands) |
| AX write | not settable | | not settable |
| AX read-back | `AXValue` readable, 500 chars before caret | | `AXValue` readable; `kAXStringForRange` gave nothing |

All **[H]**. Rules: strip trailing `\n`/`\r` from terminal-bound text; never type into a terminal; never post Return (07 open question 10 is answered: paste allowed, Return never). Multi-line dictation into a terminal whose app has not enabled bracketed paste would execute every line but the last; Halo cannot see the terminal's mode, so join lines with spaces for terminal targets (a user setting can override). macOS 26.4+ Terminal can block a paste with "Possible malware, Paste blocked"; Apple's security guide says the warning is shown "regardless of the contents of the paste", and a third-party gist says it appears only for users who have not used Terminal in 30 days or set up the Mac recently (Apple support 127377; 9to5Mac 2026-03-25) **[M/L]**. Not testable on 26.1. Wispr documents "no terminal allow-list" and a five-second wait for remote-desktop viewers **[M, vendor]**.

---

## 7. Context read, Electron and Chromium accessibility, Secure Input, IME, Fn

### 7.1 Turning on Chromium and Electron accessibility

| Method | Brave (Chromium 158) | Electron 45.3.2 | Cursor (Electron 43.8.9) |
|---|---|---|---|
| Nothing | No focused element for 3 s (-25212) | No focused element (-25212); window title readable | Same |
| `AXManualAccessibility = true` on the app | **-25205 (unsupported); no tree** | Accepted; focused element after **2,005, 2,008 and 2,020 ms** | Accepted; Monaco value still empty after 4 s |
| `AXEnhancedUserInterface = true` | -25208 returned, yet tree after **2,015 ms** | (same code path as above per source) | |
| **Read `AXRole` of the app element** | Focused `AXTextArea` with value and selection after **28 ms** | after **12 ms** | after **26 ms** |

Why **[H, source]**: Electron's `electron_application.mm` routes both flags to `enableScreenReaderCompleteModeAfterDelay:`, which waits "until there are no more state change requests within a two-second window", cancelling and rescheduling on each request. Its `accessibilityRole` override (copied from Chrome's `chrome_browser_application_mac.mm`; Electron PR #37122, merged 2023-02-06, "enable basic a11y when voice control is active") creates a scoped `kNativeAPIs` (or basic) accessibility mode immediately when an assistive app asks for the role. Every Electron app in the list (34.2 to 45.3) postdates that PR.

Also: reading `AXManualAccessibility` back returns false even while it is on, because the getter compares the mode to exactly `kAXModeComplete` (source and observation). Do not use it as a state check. Once on, re-setting is harmless.

**Rule:** on `didActivateApplicationNotification` for a Chromium-family bundle, read the app element's `AXRole` once (sub-millisecond, makes the tree ready about 30 ms later). Never toggle the flags at hotkey time; do not turn them off afterwards (the turn-off path in Electron runs only when no enable was counted). The 2 s path is still useful once per app launch for apps that need full screen-reader mode, but nothing measured here needed it. (27.3 caveat: whether an AX role read counts as "control" for the indicator is unknown; 27.3 gap open question 8 and personalization open question 8.)

### 7.2 The single AX context read at hotkey

Measured order and cost (warm): app element -> focused window title (0.1 to 0.3 ms) -> focused element (`kAXFocusedUIElementAttribute` on the **app** element; the system-wide query fails under 27.3 Choose Apps) -> role, subrole (stop here if `AXSecureTextField`) -> selected range -> `kAXStringForRangeParameterizedAttribute` for up to 500 characters before the caret -> settable check. Total median 0.6 ms warm, 17 to 38 ms for the first call from a new client to that app **[H]**. Text before the caret was available in all web engines (after the role read for Chromium), AppKit, Terminal and Catalyst; not in Monaco under Chromium, Word, or Ghostty **[H]**. "Visible thread" content (Slack channel history) was not measured; the same AX tree supplies it after the role read **[L]**.

Thread rule for Halo's process: run AX reads and writes on a dedicated thread with `AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 0.25)` set once (a per-app timeout does not cover child elements, observed as a multi-second block). Never call the target over AX from the thread that services the pasteboard promise: the bench deadlocked for about 4.5 s, the target sitting in its paste waiting for Halo's data and Halo sitting in an AX call waiting for the target **[H]**. Post the chord from a background queue.

### 7.3 Secure Event Input and password fields

- `IsSecureEventInputEnabled()` cost 16 to 19 ms per call in a fresh process; the holder PID from the IORegistry (`IOConsoleUsers[].kCGSSessionSecureInputPID`) costs 0.2 ms **[H]**. Cache and refresh on activation rather than calling at hotkey time.
- Synthetic paste and typing **landed in password fields** (AppKit 8/8) with Secure Event Input on; AX write was refused (`kAXSelectedTextAttribute` not settable) **[H]**. The OS will not stop Halo; the subrole check must.
- Stale and misattributed holders: Brave's password field enabled Secure Input, its page then moved focus while Brave was in the background, and Secure Input stayed on, attributed to Brave, while Safari and the harness were frontmost with ordinary fields focused. It cleared only when Brave was reactivated **[H]**. Apple calls the holder PID "best effort" and an open radar (48953777) documents wrong PIDs from background enablers **[M]**.
- **Rule (replaces 07 section 5.6 and 27.3 gap 12.2 step 1):** refuse insertion when the focused element's subrole is `AXSecureTextField`, or when Secure Input is on *and* its holder is the frontmost app *and* the focused element cannot be read. When another app holds Secure Input, insert normally, and name that app in the HUD only if the event-tap hotkey stops working (Secure Input blinds listen taps; the Carbon hotkey fallback from 02 still fires, 07 open question 5).

### 7.4 Input methods and marked text

- Simulated composition (`setMarkedText("ni")` in an `NSTextView`): paste and AX write each **committed the raw "ni"** and then inserted the transcript (2/2 each); Unicode typing inserted nothing (0/2) **[M for AppKit behaviour, L for real IMEs]**.
- A real IME (Pinyin, Kotoeri) also receives Unicode-string key events through TSM and may compose them; a WebKit report notes keydown suppression during composition (WebKit bug 10871) **[L]**.
- **Rule:** if the current input source's type is an input mode (`kTISPropertyInputSourceType == kTISTypeKeyboardInputMode`) or the focused element has marked text, use paste; never Unicode typing. Before pasting, warn (do not silently commit) when marked text exists: Halo cannot read marked text through a public AX attribute, so the practical check is the input-source type plus "selected range length > 0 and the selection text equals the last typed run", which is weak. Recommend: when an input mode is active, show the transcript in the HUD with one-key paste, and let the user commit their composition first. Needs the live spike (section 11).
- Unicode typing in non-Latin layouts is unaffected (it carries characters, not keycodes); paste depends only on the Cmd map (section 5.4).

### 7.5 Fn / Globe, Apple Dictation, Voice Control

- `com.apple.HIToolbox AppleFnUsageType` is **absent** on this Mac (system default). Values per nix-darwin's module: 0 Do Nothing, 1 Change Input Source, 2 Show Emoji & Symbols, 3 Start Dictation; it says the default when unset is Show Emoji & Symbols and that a restart is needed after writing it **[M, third-party]**. Halo should read it (never write it), warn when Fn is Halo's hotkey and the value is 1, 2 or 3 or absent, and deep-link to Keyboard settings. Apple's help says choosing a "press Fn twice" Dictation shortcut switches this setting to Start Dictation automatically **[M, Apple docs]**.
- Apple Dictation is enabled here (`com.apple.assistant.support "Dictation Enabled" = 1`). Dictation and Voice Control's command service both live in the `DictationIM` input method process (`/System/Library/Input Methods/DictationIM.app`, mach service `com.apple.speech.CommandAndControl.utility`) **[H, local plist]**. Because Dictation inserts through the input method, a concurrent Halo paste lands next to Dictation's marked text (section 7.4).
- Mic contention: CoreAudio process objects (`kAudioHardwarePropertyProcessObjectList`, `kAudioProcessPropertyIsRunningInput`, macOS 14+) list which processes are capturing input; the probe ran here (29 process objects, none capturing) **[H for the API, not exercised with Dictation running]**. Halo can name "DictationIM is using the microphone" and pause its own insertion. macOS lets several apps capture one input device, so this is a double-insertion risk, not a capture failure **[M]**.
- Voice Control: Electron enables basic accessibility for it through the same `accessibilityRole` path (PR #37122). No public API detects it on macOS (Apple forum 738581) **[M]**; the `DictationIM` mic check is the practical signal.

---

## 8. The v1 insertion engine: fallback order

Per dictation, decided and logged at insertion time (supersedes 07 TL;DR and section 16 ordering, refines 27.3 gap section 12.2):

1. **Target**: frontmost PID and bundle ID; focused element from the **app** element. If focus changed since key-down, re-activate the recorded window and element (FluidVoice's approach); if that fails, go to step 8. Background delivery works only for native AppKit (AX write, pid typing), never for web or Electron (section TL;DR 10).
2. **Refuse** if subrole is `AXSecureTextField` (section 7.3).
3. **Profile lookup** by bundle ID, then by AX evidence (role, `AXWebArea` ancestor, Electron framework present, Monaco's hidden textarea shape), then the class table in 4.1. User overrides win.
4. **Native AppKit and AX write allowed**: settable check, write, then read-back by character-count delta within 50 ms. On mismatch, do not retry the write (FreeFlow's rule: a second write can duplicate); fall to paste only if the value is unchanged.
5. **Paste** (every other class): resolve the layout-aware keycode (5.4); write the lazy promise with the three markers and `org.nspasteboard.source`; post Cmd down, V down, V up, Cmd up from a background queue with `.privateState`, explicit flags, after physical modifiers are released; use `CGEventPostToPid` (required under 27.3 Choose Apps; it behaved identically to the HID tap in every frontmost target here) and the HID tap only as the full-grant fallback for apps that ignore pid events (none found yet).
6. **Verify** by AX read-back for up to 150 ms (Strike budget), polling every 5 to 10 ms, off the promise thread. For terminals, match the tail of `AXValue`. For classes without read-back (Monaco/Chromium, Word, Docs), mark "landed, unverified".
7. **Restore** the clipboard only when `changeCount` is unchanged and either read-back succeeded or 1 s has passed since the chord. Skip the restore entirely when pasteboard privacy enforcement is detected (27.3 gap 12.7).
8. **Typing fallback** only if paste is impossible (no keycode for "v", paste disabled by the app, remote desktops): 20-unit chunks, except one character per event for WebKit rich editors and astral characters routed to paste; never in terminals or with an input mode active.
9. **Recovery**: text stays on the clipboard and in the HUD with paste-last, as 02 and 07 recommend.

Strike states (13 section 8.1 "unverified" already exists): verified (read-back hit), unverified (class has no read-back, or read-back budget expired with no evidence of failure), failed (read-back shows the value unchanged after 150 ms and the receipt never came). A receipt alone never counts as verified.

---

## 9. What transfers to macOS 27.3 (not measured here)

- **Choose Apps**: the 27.3 gap reports that only `CGEventPostToPid` and per-app AX work for chosen apps. Here, pid-posted Cmd+V and pid-posted Unicode typing worked exactly like the HID tap in every frontmost target on 26.1, including Electron, Chromium, WebKit, Catalyst, Word and terminals. So 27.3 open question 3 ("do Electron, Chromium and Catalyst treat pid-posted key equivalents like HID ones?") is **yes on 26.1** **[H]**; 27.3 itself still needs the run.
- 27.3 open question 4 (AX write under Choose Apps): AX write only matters for native AppKit targets anyway (section 2); for every web and Electron target it is a no-op on 26.1 regardless of grant.
- The `AXRole` trigger for Chromium is an AX call on the chosen app's own element, which the 27.3 gap lists as allowed; whether it lights the transparency indicator is unknown.
- Test matrix additions for the 27.3 run: everything in section 11 items 1 to 4, under none / Choose Apps (At Any Time) / Ask First / full.

---

## 10. Effects on earlier reports and open conflicts

| Earlier claim | Status after measurement |
|---|---|
| 07 5.2: "Native AppKit: prefer B (AX) to avoid clipboard churn" | Confirmed (15/15, 1 to 8 ms) **[H]** |
| 07 5.2: Browser plain input/textarea "AX sometimes works" | **Refuted**: 0/30 in Safari, Brave and Electron for plain fields **[H]** |
| 07 5.2: Electron "AX fails unless `AXManualAccessibility`, still flaky" | AX write fails even with it; reads need only an `AXRole` read, and `AXManualAccessibility` costs 2 s **[H]** |
| 07 5.2: "IME active: force A (paste); typing breaks" | Consistent with the simulation; real IME unrun **[M/L]** |
| 07 5.3 code: `Sauce.shared.keyCode(for: .v)` | Correct only if the resolver applies Cmd (5.4). Verify Sauce 2.5.2 on Turkish F and Russian before adopting **[L for Sauce's behaviour]** |
| 07 5.5 code: verification by `kAXNumberOfCharactersAttribute` | Works in AppKit, WebKit, Chromium, Electron, Catalyst; absent in Word and Monaco/Chromium **[H]** |
| 07 5.6 and 27.3 12.2 step 1: "Secure Input on: do not insert" | Replace with the subrole rule in 7.3 **[H]** |
| 02 TL;DR 4 and 3a: lazy promise as receipt | Diagnostic only; first read only; reproduced **[H]** |
| 13 section 8.1: Strike verified "within 150 ms" | Feasible for most classes (95th percentile 56 ms, worst 120 ms); needs "unverified" for Monaco/Chromium, Word, Docs **[H]** |
| Personalization gap: auto-learn by observing the field after paste | Possible wherever read-back works; impossible in VS Code/Cursor, Word and Docs (same list) **[H]** |

---

## 11. Remaining spikes (with pass criteria)

1. **macOS 27.3 beta 3 or RC VM**: rerun `insbench` across native, Safari, Brave, Electron, Terminal, Catalyst for every grant state; pass = section 9 statements hold, and record the indicator for paste, AX write, AX read and the `AXRole` read.
2. **Live layouts**: temporarily enable and select Dvorak, French, Russian, Turkish F, Dvorak-QWERTY Cmd (restore and disable afterwards, as FluidVoice's test does), paste into the native harness and Brave; pass = the Cmd-aware resolver pastes in all, keycode 9 fails on Dvorak and copies on Turkish F.
3. **Real IMEs**: Pinyin (`com.apple.inputmethod.SCIM.ITABC`), Kotoeri Romaji, Korean 2-Set; with and without active composition, for paste, AX write and typing in AppKit, Safari, Brave, Electron; pass = Halo never commits a user's composition silently.
4. **Clipboard managers for real**: Maccy 2.8.0, Raycast, Alfred with their default settings; record whether each reads promised data before the target. Predicted: Maccy no, Alfred yes (per #502).
5. **The real Electron apps** (Slack, Discord, Notion, Linear, Obsidian) in a scratch workspace, DM-to-self or a test vault: paste, typing, read-back, context read after `AXRole`; plus Notion's block DOM and Slack's composer for read-back.
6. **Google Docs** with and without its screen-reader support; **Gmail** compose; **Pages**, **Mail**, **Notes**, **Messages** in throwaway documents; **iTerm2**, **Warp**, a **JetBrains** IDE (with "Support screen readers" on and off), **Zoom** chat, **Outlook**.
7. **Load test**: the restore race and read-back under CPU and memory pressure (Halo's own model running), on a base M1/M2 with 8 or 16 GB.
8. **Apple Dictation and Voice Control running**: verify `micusers` names `DictationIM`, and measure double insertion.

---

## 12. Sources

Primary code and issues (dates as published):
- Electron `shell/browser/mac/electron_application.mm` (main, last touched 2026-06-17): `enableScreenReaderCompleteModeAfterDelay:` two-second window; `accessibilityRole` scoped mode; `AXManualAccessibility` getter. https://github.com/electron/electron/blob/main/shell/browser/mac/electron_application.mm
- Electron PR #37122 "enable basic a11y when voice control is active" (merged 2023-02-06): https://github.com/electron/electron/pull/37122 ; PR #47144 (2025-05-20): https://github.com/electron/electron/pull/47144
- Handy issue #502 (opened 2025-12-30, open on 2026-12-01): https://github.com/cjpais/Handy/issues/502 ; PR #2514 (2026-11-15, open): https://github.com/cjpais/Handy/pull/2514 ; issue #1904 Dvorak (2026-08-13): https://github.com/cjpais/Handy/issues/1904
- VoiceInk issue #552 (2026-03, AppleScript paste fallback restored in PR #541): https://github.com/Beingpax/VoiceInk/issues/552 (GPL-3.0; study only)
- Maccy 2.8.0 (MIT, 2026-10-26) `Maccy/Clipboard.swift`, `Defaults.Keys+Names.swift`: https://github.com/p0deje/Maccy
- FluidVoice `Tests/PasteKeyCodeCacheLiveLayoutTests.swift` (GPL-3.0; technique only): https://github.com/altic-dev/FluidVoice
- OpenJDK `NavigableTextAccessibility.m` `setAccessibilitySelectedText`: https://github.com/openjdk/jdk/blob/master/src/java.desktop/macosx/native/libawt_lwawt/awt/a11y/NavigableTextAccessibility.m
- nix-darwin `modules/system/defaults/hitoolbox.nix` (AppleFnUsageType values): https://github.com/nix-darwin/nix-darwin/blob/master/modules/system/defaults/hitoolbox.nix

Vendor and Apple documentation:
- nspasteboard.org markers: https://nspasteboard.org/
- Raycast clipboard history and API (`concealed`, v1.59.0 migration): https://manual.raycast.com/clipboard-history , https://developers.raycast.com/api-reference/clipboard
- Alfred clipboard docs: https://www.alfredapp.com/help/features/clipboard/ ; forum report on Concealed: https://www.alfredforum.com/topic/21631-ignore-proton-pass/
- Apple developer forum, clipboard history and nspasteboard types (2025): https://developer.apple.com/forums/thread/794798
- Wispr Flow, non-QWERTY layouts and terminals (pages undated, read 2026-12-01): https://docs.wisprflow.ai/articles/1621472516-flow-fails-to-detect-text-fields-or-inserts-incorrectly-on-non-qwerty-keyboard-layouts , https://docs.wisprflow.ai/articles/6478598909-using-flow-with-linux-wsl-and-terminal-applications
- Apple, "If your Mac blocks a Terminal command paste or script": https://support.apple.com/127377 ; 9to5Mac 2026-03-25: https://9to5mac.com/2026/03/25/macos-26-4-has-new-terminal-popup-warning-when-pasting-commands/ ; unverified conditions gist: https://gist.github.com/acodega/6d63bf45a7ea89ac9f614e174ce0ecab
- Google Docs canvas rendering (2021-05): https://workspaceupdates.googleblog.com/2021/05/Google-Docs-Canvas-Based-Rendering-Update.html ; screen reader use: https://support.google.com/docs/answer/6282736
- VS Code accessibility (`editor.accessibilitySupport`): https://code.visualstudio.com/docs/configure/accessibility/accessibility
- JetBrains accessibility ("Support screen readers"): https://www.jetbrains.com/help/idea/accessibility.html
- Apple Dictation help (macOS 26): https://support.apple.com/guide/mac-help/mh40584/26/mac
- Secure Input holder: https://alexwlchan.net/2021/secure-input/ ; open radar 48953777: https://openradar.appspot.com/48953777
- Voice Control detection (no API): https://developer.apple.com/forums/thread/738581
- WebKit bug 10871 (IME key events): https://bugs.webkit.org/show_bug.cgi?id=10871

---

## 13. Reproduce

All under `/private/tmp/claude-501/-Users-cameronkeith--paradev-projects-notwsprflow/a7855bd6-8353-4468-90d0-3370ca59e796/scratchpad/bench/gap-text-insertion-app-conformance/`:

- `bench/insbench.swift` (the bench; flags `--pid --client --editor --method --trials --restore-ms --lazy --markers --role-trigger --manual-ax --enhanced-ax --chunk --mark --activate --nofocus`), `bench/run.py` (matrix runner), `bench/analyze.py` and `bench/summary.txt`.
- `bench/axready.swift`, `bench/secure.swift`, `bench/layouts.swift` (+ `layouts.txt`), `bench/cmsim.swift`, `bench/micusers.swift`, `bench/clip.swift` (user clipboard save and restore).
- `web/index.html`, `web/editors.jsx`, `web/server.py` (port 8765), `web/main.js` (Electron 45.3.2 via npm in `web/`).
- `native/harness.swift`; `term/logger.py` (raw tty logger, executes nothing).
- Raw data: `bench/r-native.jsonl`, `r-safari.jsonl`, `r-brave.jsonl`, `r-electron.jsonl` (matrix); `r-cm.jsonl`, `r-cm2.jsonl` (receipts), `r-restore.jsonl`, `r-secure*.jsonl`, `r-marked.jsonl`, `r-chunk.jsonl`, `r-background.jsonl`, `r-textedit.jsonl`, `r-word.jsonl`, `r-cursor.jsonl`, `r-catalyst.jsonl`, `r-terminal*.jsonl`. `r-electron-invalid.jsonl` is a discarded run (a stale command sequence number left focus on the textarea).

Typical run: start `python3 -I web/server.py`, open `http://127.0.0.1:8765/index.html?client=brave` in the target, then `python3 bench/run.py OUT.jsonl <pid> brave textarea,cm6 hidpaste,axwrite,type 5 --role-trigger 1`.
