# Spec Delta: connected-tools

## ADDED Requirements

### Requirement: A connected call is recorded before it leaves
Before a request with the arguments of a connected call leaves the Mac, Halo SHALL have saved, safe against a power failure, which tool it calls, where the request goes and its exact arguments. If the record cannot be saved, Halo SHALL NOT send the request.

#### Scenario: The disk is full
- **WHEN** the owner presses Allow Once and the record cannot be saved
- **THEN** nothing is sent and the card says "Nothing was sent."

#### Scenario: Two presses
- **WHEN** Allow Once is pressed twice, or in two windows
- **THEN** one request is sent

### Requirement: An unfinished call is never offered again
After a quit or a crash, a call that may have left SHALL stay under its answer with the text "Sent. Halo does not know whether it worked." and without a button that sends it. This SHALL hold for calls that waited for the owner and for calls that ran without asking. A card that was still waiting SHALL be closed as not sent.

#### Scenario: Halo quits while a call is on its way
- **WHEN** Halo quits after the owner allowed a call and before the server answered
- **THEN** at the next start the card says that Halo does not know whether it worked, shows what was sent, and has no Allow button

#### Scenario: The call ran without asking
- **WHEN** the tool is set to Always allow and Halo quits before the server answered
- **THEN** at the next start the same card is there

#### Scenario: The card was still waiting
- **WHEN** Halo quits before the owner answered the card
- **THEN** at the next start the card says "Not sent." and has no Allow button

### Requirement: Halo asks after an unknown outcome
While the latest finished call of a tool in a chat has an unknown outcome, Halo SHALL show the card before the next call of that tool in that chat, whatever the setting of the tool.

#### Scenario: The model tries again
- **WHEN** a call to a tool set to Always allow ended without an answer and the model calls the tool again with other words
- **THEN** nothing is sent until Allow Once, and the card says "An earlier call may have worked."

#### Scenario: The server answers again
- **WHEN** the owner allowed one more call and the server answered it
- **THEN** the tool's own setting applies again

### Requirement: What was sent stays visible and can be erased
The card of a sent call SHALL show the server's name and address as they were and every argument in full until its chat is deleted, also after the server was renamed or removed. Redact, Delete Now and Forget SHALL erase the arguments where they erase a waiting card. The token SHALL NOT be part of the record.

#### Scenario: The server was removed
- **WHEN** the owner removes a server and opens an old chat that used it
- **THEN** the card still shows where the text went and what it was

#### Scenario: A source is erased
- **WHEN** the owner permanently deletes a note that the answer had read
- **THEN** the arguments are gone from the library file, and the card says "What was sent has been removed from this chat."

#### Scenario: A branched chat
- **WHEN** the owner branches a chat with a sent call and later redacts a meeting that the answer had read
- **THEN** the arguments are gone from both chats
