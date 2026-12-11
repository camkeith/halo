## Why

Palette and Quick Switcher rows already respond to clicks across their full width. An unselected row gives no feedback when the pointer enters its padding, making the click target hard to see. This addresses issue #62.

## What Changes

Show a neutral hover fill on the row under the pointer in either overlay mode. Keep keyboard navigation, field focus, scrolling, and VoiceOver selection tied to the keyboard-selected row.

## Capabilities

### Modified Capabilities

- `library-navigation` gains pointer feedback for overlay rows.

## Impact

The shared row in `Packages/HaloUI/Sources/HaloUI/Library/CommandOverlayView.swift` serves both modes. Quick Switcher coverage uses a registry with Notes enabled.
