# Spec Delta: notch-island

## Purpose

Retires the `add-notch-island` (v1) requirements that this change replaces, so that archiving `add-notch-island` and then this change, in that order, leaves one consistent set in `openspec/specs/`. The v1 requirements not listed here stay current: the surface switch at a state boundary, the stable width while speaking, meter timing and silence, the no-input reading, the paused state, every meeting, always-on and drag-in requirement (not built; they stay on the floating bar until their changes ship), long-running wing placement, recording consent, needles do not move, the trackpad haptic, never taking focus, interruptible motion, the two accessibility-read requirements and energy.

## REMOVED Requirements

### Requirement: Surface selection
**Reason**: It admits the island from a model allowlist, which was wrong (it admitted a notchless Mac14,7 and missed every 2025 and 2026 model).
**Migration**: notch-shape "Runtime notch detection", "Macs with a system island" and "Environments and fallback".

### Requirement: Invisible and idle at rest
**Reason**: Restated with the new sensor and monitor rules.
**Migration**: notch-presentation "Nothing at rest" and notch-shape "What you see is what you hit".

### Requirement: Merges with the hardware
**Reason**: Replaced by the one silhouette family, whose ears continue the bezel and whose walls are vertical.
**Migration**: notch-shape "One silhouette family" and "Opaque black that continues the bezel".

### Requirement: Gold only for listening and provenance
**Reason**: It names the processing ribbon, the lower chamber and the Strike, which this change removes.
**Migration**: notch-presentation "The live mark in the leading wing" (its scenario "Gold stays in its lane"); the meeting dot keeps its gold in "Meeting presentation".

### Requirement: Capture wing widths
**Reason**: Dictation widths are redefined by the silhouette table; the 56 pt capture wing is kept.
**Migration**: notch-shape "Sizes per state". Meeting and always-on widths are defined by the changes that ship those states.

### Requirement: Wing content rides out of the housing
**Reason**: Wing readings now fade with `RiderFade` while the wings land; content in expanded shapes fades in after the hull.
**Migration**: notch-presentation "Ready lands into the housing" and "Content arrives after the hull".

### Requirement: Live ribbon meter
**Reason**: The waist-outward two-band meter is replaced by the floating bar's bottom-up Listening fill (owner decision O4).
**Migration**: notch-presentation "The live mark in the leading wing".

### Requirement: Destination and timer readout
**Reason**: Restated as one trailing reading.
**Migration**: notch-presentation "One trailing reading during capture".

### Requirement: Pending destination
**Reason**: Its "Listening" announcement on an unknown destination contradicts the output-route rule (O18).
**Migration**: notch-presentation "One trailing reading during capture" (empty trailing wing until the read returns) and halo-notices "Listening is spoken by output route".

### Requirement: Truthful processing
**Reason**: The dimmed ribbon and the solid chamber are replaced by the bar's Writing streak (O4).
**Migration**: notch-presentation "The live mark in the leading wing".

### Requirement: The Strike trigger
**Reason**: The Strike is replaced by Ready; the insertion read-back is unchanged insertion behaviour and is not a notch presentation.
**Migration**: notch-presentation "Ready lands into the housing".

### Requirement: The Strike sequence
**Reason**: Replaced by Ready (lower-lobe fill and half turn, latency stamp, hold, land).
**Migration**: notch-presentation "Ready lands into the housing".

### Requirement: Strike hold setting and interruption
**Reason**: The hold and the interruption are restated for Ready and the retargeted spring.
**Migration**: notch-presentation "Ready lands into the housing", "The hotkey always wins" and "One spring, from the current state".

### Requirement: Failure ending
**Reason**: Failures are now P1 notices from one catalog, unfolding from the capture wings; the chamber no longer exists.
**Migration**: halo-notices "Catalog contents" and "Only owed answers expand without intent".

### Requirement: No-field and cancel endings
**Reason**: The no-field ending is catalog row D2 or D3; cancel retracts the wings and keeps the words for Paste Last.
**Migration**: halo-notices "Catalog contents"; notch-presentation "The last dictation's words in the dial" (the cancelled meta row).

### Requirement: Free space beside the notch
**Reason**: Menu titles are no longer read; gaps come from validated off-main window-list reads on triggers.
**Migration**: notch-shape "Menu bar gaps are read off the hotkey path". Long-running placement uses the same cached gaps when it ships.

### Requirement: Status-item reads are validated
**Reason**: On macOS 26.1 Halo's own status item has no CG window, so the own-item match made every read unknown.
**Migration**: notch-shape "Gap reads are validated".

### Requirement: Covered menu items stay clickable
**Reason**: Restated as covered bands with event-free re-tests.
**Migration**: notch-shape "Covered bands are click-through".

### Requirement: Peek on approach
**Reason**: The 4 pt peek was invisible; replaced by Aware (10 pt per side).
**Migration**: notch-presentation "Aware on a deliberate reach".

### Requirement: Peek stays visible on black
**Reason**: Restated for Aware.
**Migration**: notch-shape "Black bands open on click".

### Requirement: Passing pointers are ignored
**Reason**: The sweep filter and arming rules are restated.
**Migration**: notch-presentation "Aware on a deliberate reach" and "Opening needs fresh intent".

### Requirement: Opening the dial
**Reason**: Opening now needs fresh pointer motion and has a click-only setting.
**Migration**: notch-presentation "Opening needs fresh intent"; notch-shape "Black bands open on click"; notch-tools "Notch Settings rows".

### Requirement: Closing the dial
**Reason**: Restated with the keep zone and the pinned exception.
**Migration**: notch-presentation "Closing and hover guards".

### Requirement: Pinned controls and Esc
**Reason**: Pinned keys now include the arrows and Return, registered as session hot keys only while pinned.
**Migration**: notch-tools "Show Halo Controls" and "Pinned keys".

### Requirement: Hover guards
**Reason**: Restated with the menu guard and the cooldown.
**Migration**: notch-presentation "Closing and hover guards".

### Requirement: Dial shape keeps the menu bar usable
**Reason**: The neck is replaced by one silhouette with vertical walls; expanded shapes accept their coverage because they open only on intent or for P0 and P1.
**Migration**: notch-shape "Sizes per state", "Covered bands are click-through" and "What you see is what you hit".

### Requirement: Dial content
**Reason**: The dial now shows the last dictation by the 120 s rule and fixed icon slots; live partial words are out of scope.
**Migration**: notch-presentation "The last dictation's words in the dial" and "Words that must not show"; notch-tools "Fixed slots".

### Requirement: Dial controls
**Reason**: Record meeting, Mode and Hide are removed; controls are icons in fixed slots.
**Migration**: notch-tools "Icon controls, never text chips", "Fixed slots" and "Status menu parity".

### Requirement: Dial button hover
**Reason**: Restated for icon buttons.
**Migration**: notch-tools "Icon controls, never text chips".

### Requirement: Dial layout changes
**Reason**: Restated with the fixed slots and the click gate.
**Migration**: notch-tools "Fixed slots"; notch-presentation "Content arrives after the hull".

### Requirement: Notice replacing the open dial
**Reason**: A P0 or P1 now replaces the dial in place with the controls row at the same y; the hit test re-runs without an event.
**Migration**: halo-notices "One notice at a time, in order"; notch-shape "What you see is what you hit".

### Requirement: Notices
**Reason**: Replaced by one catalog for the notch and the bar, with tiers and lives by action (4 s v1 life replaced, O2).
**Migration**: halo-notices, every requirement.

### Requirement: Deadbeat springs
**Reason**: Bodies no longer drop on `settle`; expanding uses `unfold` and every spring is retargeted with velocity.
**Migration**: notch-presentation "One spring, from the current state".

### Requirement: Full-screen apps
**Reason**: Restated for Aware and click-only opening.
**Migration**: notch-shape "Black bands open on click".

### Requirement: Presenting, hiding and system events
**Reason**: Automatic screen-share detection is deferred; this change ships the manual Hide While Presenting mode.
**Migration**: notch-shape "Hide While Presenting draws nothing", "Environments and fallback" and "Metrics from screen widths"; notch-tools "Hide While Presenting state".

### Requirement: Reduce Motion
**Reason**: Processing no longer shows full gold with "Writing"; restated for the bar's stills.
**Migration**: notch-presentation "Reduce Motion".

### Requirement: Increase Contrast and color independence
**Reason**: Restated for the new keyline, the Aware edge and the role badges.
**Migration**: notch-presentation "Accessibility of the island"; halo-notices "The role badge".

### Requirement: VoiceOver
**Reason**: "Listening" now follows the output route, and the inserted announcement drops the latency.
**Migration**: halo-notices "Announcements have one owner" and "Listening is spoken by output route".

### Requirement: Accessibility element
**Reason**: Restated with the state values.
**Migration**: notch-presentation "Accessibility of the island".

### Requirement: Island settings
**Reason**: The notch rows change (Open the notch, Trackpad feedback when the notch opens, Show recent dictations) and notices get their own section.
**Migration**: notch-tools "Notch Settings rows"; halo-notices "Notices Settings". "Keep the meeting timer in the notch" and the drop-actions toggle are added by the changes that ship meetings and drag-in.
