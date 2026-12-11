## 1. Shared overlay row

- [x] 1.1 Add local hover tracking and the neutral fill to `OverlayRowView`. Check that moving across row padding preserves keyboard selection and the selected row’s full fill.
- [x] 1.2 Use the ledger hover fill in Trash and Move to a Folder. Check the row mapping and preserve single-click selection and explicit Restore and Move commands.

## 2. Verification

- [x] 2.1 Mount the Palette and a Notes-enabled Quick Switcher with distinct result IDs. In light and dark appearances, move into an unselected row’s padding and out again. Verify the fill appears and clears, the field retains focus, scroll offset stays fixed, and only the keyboard-selected row has the VoiceOver selected trait.
  - Keyed macOS checks measured hover fill entry and exit with unchanged focus and scroll. A subsequent cross-process accessibility check of both overlays in both appearances found that only the keyboard-selected row exposed `AXSelected` before, during, and after hover. [Issue #62](https://github.com/camkeith/halo/issues/62)
- [x] 2.2 With the pointer over one row, press Return and verify exactly one effect for the selected row. Reopen and click the other row’s padding and verify exactly one effect for the clicked ID. Run the existing command overlay keyboard tests.
- [x] 2.3 Hover and leave rows in Trash and Move to a Folder in light and dark appearances, including Top level and filtered results. Verify the fill, selected row, focus, scroll position, and explicit Restore and Move behavior.
  - Eight keyed macOS cases verified hover entry and exit, unchanged focus and scroll, one-click selection, and explicit Restore and Move to the expected target. [PR #72](https://github.com/camkeith/halo/pull/72)
