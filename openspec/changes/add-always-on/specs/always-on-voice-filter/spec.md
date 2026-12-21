## ADDED Requirements

### Requirement: Only my voice
With Only my voice, Halo SHALL drop speech that is not the owner's before it is stored or transcribed, keep no numbers that describe another person's voice, and mark lines it is unsure about with "May not be you". The setting SHALL become the default once the owner has a voiceprint and has agreed to its use for Always-on, and SHALL NOT apply to meetings.

#### Scenario: Another person speaks
- **WHEN** someone else speaks near the Mac and the owner is silent
- **THEN** no audio, no words and no mark of that speech is in the library

#### Scenario: Both speak at once
- **WHEN** the owner speaks over someone
- **THEN** the owner's words are kept, and the page says that others' words may be in them

### Requirement: A second use needs a second yes
Halo SHALL NOT use the owner's voiceprint to decide what is recorded until the owner has agreed to that use in the consent sheet, also when the voiceprint already exists.

#### Scenario: A voiceprint made for meetings
- **WHEN** the owner agreed only to being recognized in meetings and chooses Only my voice
- **THEN** Halo shows the new consent sheet first, and Cancel changes nothing

### Requirement: It never widens by itself
If the voiceprint is deleted or cannot be read while Only my voice is chosen, Always-on SHALL pause until the owner chooses.

#### Scenario: Voiceprint deleted
- **WHEN** the owner deletes their voiceprint
- **THEN** Always-on pauses with a reason and records everything only if they choose Everything I hear

### Requirement: Measured before it ships
The filter SHALL ship only if, on speech it was not tuned on and lasting 2 seconds or more, it keeps at least 97 % of the owner's words and drops at least 90 % of other speech.

#### Scenario: Target missed
- **WHEN** the measurement misses either number
- **THEN** the setting is not shown and Everything I hear stays the only behavior
