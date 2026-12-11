## Context

`OverlayRowView` owns the padded rectangular hit area and the rounded selection background. Its parent runs the clicked row by identity. Changes to `model.selection` drive scroll-to-row and keyboard activation.

## Decisions

Track pointer presence locally in each row, whose SwiftUI identity is the result ID. Apply hover across the existing content shape. Use the existing rounded rectangle and horizontal inset, with `HaloTokens.Color.selection` at 0.6 opacity, matching `LedgerSelectionPainter`. Give the keyboard-selected row its existing full-opacity fill even when hovered.

Keep the existing tap handler and accessibility traits. Pointer entry and exit update only the background. Arrow keys can still scroll the selected result into view.
