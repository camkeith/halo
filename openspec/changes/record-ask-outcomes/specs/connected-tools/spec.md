# Spec Delta: connected-tools

## ADDED Requirements

### Requirement: A connected call is recorded before it leaves
Before a request with the arguments of a connected call leaves the Mac, Halo SHALL have saved, safe against a power failure, which tool it calls, where the request goes and its exact arguments. If the record cannot be saved, Halo SHALL NOT send the request.

#### Scenario: The disk is full
- **WHEN** the owner presses Allow Once and the record cannot be saved
- **THEN** nothing is sent, and the card at once says "Not sent." and has no Allow button

#### Scenario: A source is erased before the call leaves
- **WHEN** a dictation, a chat, a note or a meeting that the answer has read is erased, or the meeting is moved to Trash, before Allow Once is pressed
- **THEN** nothing is sent, and the words are not stored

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

### Requirement: A call that was not sent says so
When the owner presses Don't Allow or Stop, when 5 minutes pass without an answer, when Offline is turned on while the card waits, or when an allowed call cannot be recorded, Halo SHALL close the card once and for good with "Not sent." The card SHALL keep the server's name and address as they were and SHALL NOT keep the arguments. This SHALL hold after a restart, after the server was removed and in a branched chat.

#### Scenario: Don't Allow, then the server is removed
- **WHEN** the owner presses Don't Allow, removes the server and opens the chat after a restart
- **THEN** the card names the server and its address, says "Not sent." and has no button

#### Scenario: Allow and the time limit at the same moment
- **WHEN** Allow Once is pressed at the moment the 5 minutes end
- **THEN** either the call is sent once, or the card says "Not sent." and nothing is sent

### Requirement: Halo asks after an unknown outcome
Halo SHALL look at the calls of a tool of a server in a chat that reached the server or may have reached it, also when it could not save how a call ended. While the newest of them has an unknown outcome, Halo SHALL show the card before the next call of that tool in that chat, whatever the setting of the tool. A call that was not allowed, or that never left the Mac, SHALL NOT end this.

#### Scenario: The model tries again
- **WHEN** a call to a tool set to Always allow ended without an answer and the model calls the tool again with other words
- **THEN** nothing is sent until Allow Once, and the card says "An earlier call may have worked."

#### Scenario: The outcome could not be saved
- **WHEN** a call to a tool set to Always allow was sent, Halo could not save how it ended, and the model or a later question calls the tool again
- **THEN** nothing is sent until Allow Once

#### Scenario: The owner says no to the second try
- **WHEN** a call to a tool set to Always allow ended without an answer, the model tries again, the owner presses Don't Allow, and the model or a later question calls the tool once more
- **THEN** the card appears again, and nothing is sent without Allow Once

#### Scenario: The second try never leaves
- **WHEN** the owner allows the second try and it never leaves the Mac, for example because there is no connection
- **THEN** the next call of the tool shows the card again

#### Scenario: The server answers again
- **WHEN** the owner allowed one more call and the server answered it, with a result or with an error
- **THEN** the tool's own setting applies again

### Requirement: What was sent stays visible with its chat
Until its chat is erased, the card of a sent call SHALL show the outcome and the server's name and address as they were, also after the server was renamed or removed. It SHALL show every argument in full until the text is erased with a source. The token SHALL NOT be part of the record.

#### Scenario: The server was removed
- **WHEN** the owner removes a server and opens an old chat that used it
- **THEN** the card still shows where the text went and what it was

### Requirement: Erasing a source erases what was sent
When something an answer has read is erased, Halo SHALL erase the arguments of the answer's calls from the library, also in branched chats. This SHALL hold whether the answer cites it or not, and whether Halo found it through the search index or not. It covers dictations, other chats, meetings, notes and memories. The card SHALL then say "What was sent has been removed from this chat."

#### Scenario: A note is deleted for good
- **WHEN** the owner permanently deletes a note that the answer had read, or removes the version that was read from its History
- **THEN** the arguments are gone from the library file, and the card says "What was sent has been removed from this chat."

#### Scenario: The index had not reached the item
- **WHEN** Ask finds a note or a meeting before the search index has reached it, or only by its title, sends its words and does not cite it, and the owner then deletes the note for good or moves the meeting to Trash
- **THEN** the arguments are gone from the library file

#### Scenario: A version that was read before the index reached it
- **WHEN** Ask has read a note that was not indexed yet, the owner edits the note and later removes its earlier versions
- **THEN** the arguments are gone from the library file

#### Scenario: A dictation that the answer does not cite
- **WHEN** Ask reads a dictation, sends its words to a server and does not cite it, and the owner erases the dictation
- **THEN** the arguments are gone from the library file, and the card still shows the server, its address and the outcome

#### Scenario: Keep dictations ends
- **WHEN** an answer read a dictation and sent text to a server, and Halo later erases the dictation because the time in Keep dictations is over
- **THEN** the arguments are erased with it

#### Scenario: Another chat is deleted
- **WHEN** the answer had read a message of another chat, and that chat is erased by the owner or by Keep chats
- **THEN** the arguments are gone from the library file

#### Scenario: A meeting goes to Trash
- **WHEN** the owner moves a meeting that the answer had read to Trash and later puts it back
- **THEN** the arguments are gone and do not come back

#### Scenario: Trash alone, for a dictation, a chat or a note
- **WHEN** the owner moves a dictation, another chat or a note that a finished answer has read to Trash
- **THEN** the card may keep showing what was sent, until the item is deleted for good

#### Scenario: Forget
- **WHEN** the owner forgets a memory that was in the answer's prompt
- **THEN** the arguments are gone from the library file, also when they hold only a part of the memory

#### Scenario: A branched chat
- **WHEN** the owner branches a chat with a sent call and later redacts a meeting that the answer had read
- **THEN** the arguments are gone from both chats
