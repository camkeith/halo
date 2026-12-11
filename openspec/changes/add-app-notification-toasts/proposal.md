## Why

Halo currently presents recovery, learning, and dictation notices through the floating bar, an expanded notch panel, or a status line in the menu. An in-app toast makes feedback easier to find while the current window stays focused.

## What Changes

- Put transient notices in a compact toast inside the current Halo window. Give background users a nonactivating toast with the same actions.
- Retire expanded notch notice cards and transient menu status rows. Allow a subtle notch cue that preserves capture and control behavior.
- Preserve the actions and confirmation rules for recovered dictations, Paste, Teach Halo, and Undo. Keep the durable Recovered Dictations navigation entry until the user has seen the recovered items.

## Capabilities

### New Capabilities

- `app-notification-toasts` defines notice presentation and action behavior.

### Modified Capabilities

- `notch-island` permits a compact cue alongside its existing capture and control surfaces.
- `halo-notices`, `notch-shape` and `notch-tools` retire the old transient notice surfaces.

The notice changes apply after `improve-notch-island` establishes the affected notch requirements.

## Impact

Touches AppDelegate notification routing, the managed window overlays, floating bar and notch notice presentation, and the menu status row.
