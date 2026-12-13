## Why

Halo currently presents recovery, learning, and dictation notices through the floating bar, an expanded notch panel, or a status line in the menu. An in-app toast makes feedback easier to find while the current window stays focused.

## What Changes

- Put transient notices in a compact toast inside the current Halo window. Give background users a nonactivating toast with the same actions.
- Retire expanded notch notice cards and transient menu status rows. When a toast posts while the notch draws a shape, play one subtle, neutral, self-clearing notch cue that preserves capture and control behavior.
- Give later features one presenter API for their toasts (a key, predefined copy, up to two one-shot actions), so Ask and meetings do not wire themselves into the notice center.
- Preserve the actions and confirmation rules for recovered dictations, Paste, Teach Halo, and Undo. Keep the durable Recovered Dictations navigation entry until the user has seen the recovered items.
- Report passive Library, Dictionary and Snippets outcomes through the same toast. Keep confirmations for operations awaiting a decision and keep correctable errors with the active editor.

## Capabilities

### New Capabilities

- `app-notification-toasts` defines notice presentation and action behavior.

### Modified Capabilities

- `notch-island` adds a subtle cue alongside its existing capture and control surfaces.
- `halo-notices`, `notch-presentation`, `notch-shape` and `notch-tools` retire the old transient notice surfaces.
- `library-organization` delivers post-write refusals and Undo outcomes through toasts with their existing explanations.

The notice changes apply after `improve-notch-island` establishes the affected notch requirements.

## Impact

Touches AppDelegate notification routing, the managed window overlays, floating bar and notch notice presentation, and the menu status row. The additional routes reach the Library window model, dictation deletion, and the Dictionary and Snippets pane models.
