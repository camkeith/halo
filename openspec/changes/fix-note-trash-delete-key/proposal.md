## Why

The note-only Trash list can receive a physical Delete key from AppKit without dispatching SwiftUI's Delete command. The focused list should open the same confirmation that its row menu opens.

## What Changes

- Handle plain backward and forward Delete in the focused Trash list.
- Open the existing confirmation for the one selected note.
- Preserve modified shortcuts and text editing outside the list.
- Check current Trash membership when the confirmed deletion executes.

## Capabilities

### Modified Capabilities

- `library-organization` specifies keyboard Delete in the Trash list.

## Impact

The Trash list consumes plain Delete when it can open the existing note confirmation.
