## Context

The running app routes recovery and personal notices through AppDelegate and renders dictation feedback through Floating Bar or IslandHost. User-facing delivery currently includes a menu status row. The prior notch spec describes an expanded card containing notice text and one action.

## Goals

- Reuse the existing notice messages and named action closures. Keep one owner for presentation, accessibility announcement, action consumption, and expiration.
- Deliver to the focused Halo content window without moving its current responder. Deliver to a nonactivating app-owned toast while another app is active.
- Retain the approved hourglass, writing animation, and dial controls.

## Decisions

1. Implement a shared compact card aligned to the trailing edge of the current window. Mount it above the owned window content so toast state does not replace the collection, sidebar, or Settings tab controller.
2. Keep the notice identity with the dismissal timer and action. An expiring or replaced notice cannot dismiss a later entry. Make the primary action optional and consume it before running the closure.
3. Route personal notices and recovery first, then move dictation failures once their handoff behavior is verified. Keep the recovery menu command as the path back after expiry.
4. Use a nonactivating toast for feedback while working outside Halo. Map any notch cue into the existing surface without expanding the body or changing its hit area. Final appearance gets a keyed light and dark review.

## Verification

Check focused and external routing, original Open/Paste/Undo/Add payloads, timeout and replacement, long copy, VoiceOver, keyboard and pointer interaction, Reduce Motion, and notch and non-notch appearance. Review the menu once the toast routes are in place.
