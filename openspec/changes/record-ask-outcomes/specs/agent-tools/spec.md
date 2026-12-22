# Spec Delta: agent-tools

## ADDED Requirements

### Requirement: Halo says when nothing was changed
When the model tried to change the library in an answer and no change was made or is waiting for the owner, Halo SHALL show "Nothing was changed in your library." under the finished answer. The app SHALL decide this from its own records, never from the words of the answer. The line SHALL still be there after a restart and in a branched chat.

#### Scenario: The change was refused
- **WHEN** the model calls `create_note` with a title that is taken, gives up and writes "I created the note"
- **THEN** the line stands under the answer

#### Scenario: The second try worked
- **WHEN** the model's first call is wrong and its second creates the note
- **THEN** the card of the new note is shown, and the line is not

#### Scenario: A card is waiting
- **WHEN** the only change waits for Do It
- **THEN** the card is shown, and the line is not

#### Scenario: A plain question
- **WHEN** the model answers without calling a tool that changes something
- **THEN** no line is shown
