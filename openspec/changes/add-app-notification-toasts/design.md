## Context

The running app routes recovery and personal notices through AppDelegate and renders dictation feedback through Floating Bar or IslandHost. User-facing delivery currently includes a menu status row. The prior notch spec describes an expanded card containing notice text and one action.

## Goals

- Reuse the existing notice messages and named action closures. Keep one owner for presentation, accessibility announcement, action consumption, and expiration.
- Deliver to the focused Halo content window without moving its current responder. Deliver to a nonactivating app-owned toast while another app is active.
- Retain the approved hourglass, writing animation, and dial controls.

## Decisions

1. Implement a shared compact card aligned to the trailing edge of the current window. Give each Halo content window an overlay in its own view tree. Settings shares its presentation across tabs and draws it only in the selected pane, preserving its native tab controller.
2. Keep the notice identity with the dismissal timer and action. An expiring or replaced notice cannot dismiss a later entry. Make the primary action optional and consume it before running the closure.
3. Route personal notices and recovery first, then move dictation failures once their handoff behavior is verified. Keep the recovery menu command as the path back after expiry.
4. Use a nonactivating toast for feedback while working outside Halo. Map any notch cue into the existing surface without expanding the body or changing its hit area. Final appearance gets a keyed light and dark review.
5. Publish a typed outcome from the operation that finishes. Pass one posting callback from AppDelegate into the Library window host and through the Settings window sources to both pane environments. Map those results to dismiss-only catalog notices with stable keys for the operation and pane. The existing notice center owns timing, routing and announcement. Keep the Teach Halo confirmation payload and its one-shot action independent of these outcomes.
6. Reuse the existing Library reasons, import format and size explanations, and counted skip summaries. Use only predefined reasons and counts in the rendered copy, accessibility announcements and queue. Keep file paths, names, imported text, snippet expansions, raw errors and row identifiers out of those payloads and logs.
7. For an import, keep pending rows only when there is a positive count to confirm. Refusals and zero additions end the operation without a write or Undo registration. Destructive Library actions and transcription retry retain their confirmation dialogs. Keep invalid input, duplicate correction and failed saves with a still-open editor so the owner can correct the draft. Keep locked or unavailable pane states and the persistent bulk-erasure result visible at their source.
8. A required post-operation result can arrive while privacy or capture rules suppress the toast. Preserve the result for the next eligible presentation under its queue key. Announce it once on delivery. For incomplete single-dictation erasure, make the toast the owner of the announcement currently emitted by the Dictations model. The removed item stays removed.

## Verification

Check focused and external routing, original Open/Paste/Undo/Add payloads, timeout and replacement, long copy, VoiceOver, keyboard and pointer interaction, Reduce Motion, and notch and non-notch appearance. Review the menu once the toast routes are in place.
