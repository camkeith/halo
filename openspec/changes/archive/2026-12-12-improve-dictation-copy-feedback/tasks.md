## 1. Copy behavior

- [x] 1.1 Test failed writes, repeated detail copies, and multi-row order. Show a confirmation only for content the pasteboard accepts.
- [x] 1.2 Update the shared ledger row and dictation detail to use the copy icon and checkmark with the same two-second hold, accessible name, and Reduce Motion behavior.
- [x] 1.3 Show the Copy confirmation during a retry and resume Writing after it expires. Verify the shared row offscreen.
- [x] 1.4 Use the same saved text in Home, Search and Dictations when a dictation has a correction, an undone AI edit, or a blank legacy cleanup. Verify Copy availability, previews, and original bytes in populated encrypted-store tests.
  - Nine saved-text cases compare the stored detail, bounded history preview, Library Copy availability and full Copy payload. The regression reports 20 failures on the prior implementation and passes with all 284 HaloData tests on the fix.

## 2. Verification

- [x] 2.1 Verify the focused Swift tests, strict OpenSpec validation, lint and the App build.
- [x] 2.2 Exercise a one-click copy in Home, Dictations, Search, and dictation detail. Verify elapsed feedback, fixed timestamp, accessible names, and light/dark appearances in the mounted app.
  - Mounted signed build `d5fe111c` passed both appearances in Home Timeline and List, Dictations, Search, and detail. Each Copy wrote the expected text once to the private test pasteboard, showed the checkmark for about two seconds, and restored its glyph. Row cases preserved the timestamp and selection, exposed a named Copy action, and opened the correct record on a separate single click. Detail exposed an enabled Copy button with its accessible name. [Verification issue](https://github.com/camkeith/halo/issues/92).
