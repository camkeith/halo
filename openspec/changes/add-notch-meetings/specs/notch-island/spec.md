# Spec Delta: notch-island

## REMOVED Requirements

### Requirement: Meeting presentation
**Reason**: It belongs to the first notch design and was never built. The word "Recording" in the dial, the menu and VoiceOver, and the dot beside a dictation's mark, are kept.
**Migration**: notch-meetings "A meeting shows at the notch" and "Dictation inside a meeting at the notch".

### Requirement: Meeting pause
**Reason**: A pause now shows the full form again for 10 seconds, so the person sees that it took effect.
**Migration**: notch-meetings "A meeting shows at the notch" and "The meeting settles to a dot".

### Requirement: Paused meeting settles
**Reason**: It depends on the long-running placement and on the setting "Keep the meeting timer in the notch", neither of which exists.
**Migration**: notch-meetings "The meeting settles to a dot".

### Requirement: Meeting settles to a dot
**Reason**: It settles to one wing on one side and depends on the same setting.
**Migration**: notch-meetings "The meeting settles to a dot".

### Requirement: Long-running wing placement
**Reason**: The gap left of the housing is never known, so a rule that needs it would never draw a wing there. A settled meeting is 24 pt on each side and lets clicks through.
**Migration**: notch-meetings "The meeting settles to a dot" and "The settled dot is idle and click-through". A later always-on form defines its own size.

## MODIFIED Requirements

### Requirement: Recording consent stays visible
A meeting SHALL always be shown at the notch or on the floating bar, except while hidden for presenting, on a locked screen, or while a dictation holds the floating bar. During that dictation Halo's menu bar item SHALL carry the meeting's timer. While Halo's status item is visible, its timer MAY carry the words for a notch that has settled to the dot. While the status item is hidden behind the housing, the notch SHALL keep the mark, the dot and the timer. An always-on capture SHALL always be shown by the menu bar item.

#### Scenario: Halo's item hidden by the notch
- **WHEN** a meeting is recording at the notch and macOS has hidden Halo's menu bar item behind the housing
- **THEN** the notch keeps showing the mark, the gold dot and the timer, also while Halo is hidden for 1 hour

#### Scenario: Item visibility cannot be confirmed
- **WHEN** a meeting has settled and Halo has not found its menu bar item hidden behind the housing
- **THEN** the notch shows the dot and the menu bar item shows the timer, so neither is the only indicator
