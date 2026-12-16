# Spec Delta: ask-library

## Purpose

Defines how Ask chats are kept in the encrypted library: the conversation tree, deduplicated attachments per version, search, Trash and Undo, retention, and the cited excerpts as derived data.

## ADDED Requirements

### Requirement: Chats are stored as a tree in the encrypted library
Ask SHALL store each chat in the encrypted library as conversations, turns, versions and replies, where a turn follows a specific version of the previous turn and each version has exactly one selected sibling per turn. The schema SHALL be added by a new migration whose SHA-256 is pinned, and no existing migration SHALL change.

#### Scenario: Migration
- **WHEN** a library at `v6-retry-previous` opens with this build
- **THEN** the Ask migration runs once, its identifier is recorded, and existing dictations, notes and dictionary rows are unchanged

#### Scenario: Selected path
- **WHEN** turn 2 has versions a and b, and version b of turn 2 has a turn 3
- **THEN** selecting version a shows turns 1 and 2 only, and selecting b shows turns 1 to 3

### Requirement: Attachments are stored once and referenced per version
Attachment content SHALL be stored once per SHA-256 content hash as a per-file AES-256-GCM file in the library's `Attachments/` directory, with its wrapped key and metadata in the encrypted database, and linked to each version that uses it. File names SHALL not reveal the content hash. Removing an attachment from one version SHALL remove only that version's link, and content (its row and its file) SHALL be deleted only when no version references it.

#### Scenario: Shared content
- **WHEN** two chats attach the same PDF
- **THEN** the library holds one copy of its content, and deleting one chat for good leaves the other chat's attachment readable

#### Scenario: Fork keeps the original's attachment
- **WHEN** version 2 of a message drops a file that version 1 has
- **THEN** version 1 still lists and previews that file

### Requirement: Draft attachments stay in memory
Attachments of an unsent draft SHALL stay in memory and SHALL be written to the library only when the message is sent. An attachment file whose send did not commit SHALL be removed at the next open.

#### Scenario: Removed before sending
- **WHEN** the owner attaches a file to a draft, removes the card and sends
- **THEN** nothing of that file is written to the database or to `Attachments/`

#### Scenario: Interrupted write
- **WHEN** Halo stops after writing an attachment file but before its send committed
- **THEN** the next open removes that file

#### Scenario: Another store sweeps during a send
- **WHEN** a send has written a new encrypted attachment and another store opens the same library before the send commits
- **THEN** cleanup preserves the file through the commit and the attachment opens after the library reopens

#### Scenario: Orphan cleanup waits for a checkpoint
- **WHEN** cleanup identifies an unreferenced Ask file and a peer reader prevents a full WAL truncate
- **THEN** the file stays on disk until a retry identifies it as unreferenced, completes the truncate and verifies its identity

### Requirement: Chats are searchable
Library search SHALL find chats by title, the owner's words and Halo's words, return the chat as the hit, and open it at the matching message. Ask's own evidence search over chats SHALL match only titles and the owner's words. A reply's words SHALL enter the index when the reply reaches a final state, not on every partial save, and the index SHALL use FTS5 secure-delete.

#### Scenario: Finding an old answer
- **WHEN** the owner searches the library for a phrase that appears only in a Halo reply
- **THEN** the chat appears in the results and opens at that reply

### Requirement: Trash first with Undo
Moving a chat to Trash SHALL keep it, all its versions, replies and attachments for 30 days, show an Undo notice and support ⌘Z. The Trash section SHALL be shown whenever it holds anything and SHALL list each item's kind, when it was deleted and the days left, with Put Back and Delete Now. Delete Immediately SHALL ask first, naming what is lost.

#### Scenario: Trash and Undo
- **WHEN** the owner moves a chat with two versions and three attachments to Trash and presses ⌘Z
- **THEN** the chat is back with both versions, their replies and all three attachments

#### Scenario: Trash appears
- **WHEN** the Trash holds one chat and no notes
- **THEN** the sidebar shows the Trash section with that chat's row

#### Scenario: A chat is restored before Delete Now from Trash
- **WHEN** the owner confirms Delete Now from a Trash row after another store has restored that chat
- **THEN** Halo keeps the chat, attachments, running reply, queued draft and unread notice, refreshes Trash, and omits the deletion announcement

#### Scenario: Purge after 30 days
- **WHEN** a chat has been in Trash for 30 days
- **THEN** it is deleted with everything it owns, and attachment content no other chat references is removed

### Requirement: Empty Trash includes chats
Empty Trash SHALL be offered whenever Trash holds anything, chats included, and SHALL erase every trashed chat and note after a confirmation that counts them by kind.

#### Scenario: Empty Trash with chats in it
- **WHEN** the Trash holds three chats and the owner chooses Empty Trash…
- **THEN** the confirmation reads "Erase 3 chats now?" (with a note too, "Erase 3 chats and 1 note now?"), and confirming deletes those chats with everything they own and removes attachment content no other chat references

#### Scenario: A check after the erase fails
- **WHEN** the Trash holds a chat and a note, the chat is open, and the check that follows the erase fails
- **THEN** Halo says the change was not made, yet the erased chat closes and leaves Quick Ask and its notices, and its unshared attachment content is removed by the next cleanup pass

### Requirement: Chat retention
Settings › Ask › Keep chats SHALL default to Forever, with 1 year, 90 days and 30 days. Chats whose last activity is older than the window SHALL be deleted without passing through Trash. Shortening the window SHALL first say how many chats it would delete and ask.

#### Scenario: Shortening the window
- **WHEN** the owner changes Keep chats from Forever to 90 days and 12 chats are older
- **THEN** Halo asks "Delete 12 chats older than 90 days?" and deletes them only on confirmation

### Requirement: Cited excerpts are derived data
Each reply's cited excerpts SHALL be registered derived data: when the cited dictation, note or meeting is purged, its excerpts in chats SHALL be removed and the source card SHALL say "This source was deleted."

#### Scenario: Deleting a cited dictation
- **WHEN** a dictation cited by a chat is deleted from Dictations
- **THEN** the chat's source card for it reads "This source was deleted." and the excerpt is no longer in the database

### Requirement: Delete All Chats
Settings › Ask › Delete All Chats… SHALL stop every reply still writing or waiting, then move every chat to Trash in one transaction with one change set per chat and one Undo for all of them, unless the confirmation's "Erase Immediately" is chosen. The main window SHALL show the change at once. No reply of an erased chat SHALL stay in memory or hold up Quit.

#### Scenario: Default delete all
- **WHEN** the owner confirms Delete All Chats… without "Erase Immediately"
- **THEN** every chat is in Trash, a toast offers Undo, and one Undo (the toast or ⌘Z in Settings) restores them all

#### Scenario: Erase while a reply writes
- **WHEN** the owner chooses Erase Immediately while a reply is writing, and then quits Halo
- **THEN** the reply stops, every chat and its files are deleted, and Halo quits without asking about a reply it could not save

#### Scenario: A chat with hundreds of turns
- **WHEN** a chat with 600 turns is erased, or its 30 days in Trash are over
- **THEN** it is deleted, and the same retention pass still deletes the dictations and audio that are due
