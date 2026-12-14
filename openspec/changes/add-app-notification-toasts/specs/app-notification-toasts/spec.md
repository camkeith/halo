## Purpose

Halo presents transient feedback where the owner can read and act on it without losing their current task.

## ADDED Requirements

### Requirement: Toast follows the focused app surface

When a visible Halo content window is key, Halo SHALL show the notice as a dismissible toast inside that window. Outside Halo it SHALL show an equivalent nonactivating toast. Passive feedback SHALL preserve keyboard focus, scroll position, and the original typing target.

#### Scenario: Recovery with the Library open

- **WHEN** background recovery completes with the Library key
- **THEN** a toast announces the recovery once and its Open action selects the correct dictation.

#### Scenario: Dictating into another app

- **WHEN** Halo needs to show a dictation failure or recovery notice while another app is frontmost
- **THEN** the toast preserves that app and the existing Paste or Open action behavior.

### Requirement: Notice lifetime and actions

A toast SHALL expose its message, optional action, and dismissal to accessibility. Actions SHALL run at most once and retain the original recovery item or dictionary change. Halo SHALL announce each delivered toast once. Hover and keyboard focus SHALL give the owner time to act. Reduce Motion SHALL remove positional animation.

#### Scenario: An unusually long app or device name

- **WHEN** notice text would grow beyond the compact card
- **THEN** the card keeps its action and dismiss controls visible and exposes the full text to accessibility

#### Scenario: Teach Halo confirmation

- **WHEN** Halo offers to add text from the clipboard
- **THEN** only an explicit Add action stores it and dismissal makes no change.

#### Scenario: A later notice replaces one already shown

- **WHEN** the next toast appears while an earlier toast is being dismissed
- **THEN** the earlier timeout cannot dismiss the new toast or invoke its action.

#### Scenario: Paste Last Transcript is rejected again

- **WHEN** the clipboard refuses a Paste Last Transcript write while the earlier rejection's toast is still shown or after it closed
- **THEN** Halo presents the rejection toast again as a new presentation and announces it again, and no dictation session's state changes.

### Requirement: Status menu

Halo SHALL present transient outcomes in toasts and remove their duplicate status rows from the menu. When presentation is suppressed, the existing durable commands SHALL remain available. The Recovered Dictations entry SHALL remain available until the owner sees the recovered list.

#### Scenario: Returning to recovery after the toast expires

- **WHEN** the recovery toast closes before the owner opens it
- **THEN** the menu still offers Recovered Dictations and routes to the correct item.

#### Scenario: Viewing Dictations before recovery finishes

- **WHEN** the owner views Dictations before the launch recovery batch finishes
- **THEN** the menu keeps Recovered Dictations cleared for that batch, and successful recovery still delivers one toast whose Open action selects the newest successful item.

### Requirement: Report passive Library and Settings outcomes

Halo SHALL present a dismissible toast for a refused Library write, unavailable or partly applied Undo or Redo, grouped Undo or Redo stopped by a write failure, and incomplete erasure after a dictation was removed. It SHALL also present a toast for a Dictionary or Snippets import refusal, a zero-addition summary, or a failed save or Undo after its editor has closed. A destructive operation or a retry requiring consent SHALL retain its confirmation.

#### Scenario: A grouped Undo or Redo write fails

- **WHEN** one write in a grouped Library Undo or Redo throws
- **THEN** the group stops, the Library refreshes, and one dismissible toast says "Undo stopped" or "Redo stopped"
- **AND** the toast says that the reciprocal command is available for the steps Halo completed when any inverse was recorded
- **AND** the toast says the attempt added no reciprocal command when no inverse was recorded

#### Scenario: An erased dictation still has pending cleanup

- **WHEN** an individual dictation is removed from the library but Halo cannot finish erasing its data
- **THEN** the item stays removed and one toast reports “Erasure incomplete” and “Dictation removed. Some data could not be erased.”

#### Scenario: A confirmed dictation deletion is refused

- **WHEN** Halo cannot delete the confirmed dictation
- **THEN** the dictation remains available and one toast explains that it was kept.

#### Scenario: A later deletion succeeds after an earlier refusal

- **WHEN** a later deletion commits for the same dictation
- **THEN** Halo withdraws its pending or visible refusal. Recording or deleting another dictation leaves the refusal eligible for delivery.

#### Scenario: An import has no entries to write

- **WHEN** a Dictionary or Snippets file is refused for size or format, or it contains no new valid entries
- **THEN** the toast explains the refusal or gives the existing skip counts, the pane releases the pending import, and the store records no changes

#### Scenario: An import has entries to write

- **WHEN** the preview contains one or more new valid entries
- **THEN** the pane shows the count and any skips in the existing Import and Cancel confirmation, and only explicit Import writes the rows in one undoable change set

#### Scenario: An editor can correct the error

- **WHEN** a word or snippet draft fails validation or cannot be saved while its editor remains open
- **THEN** the draft retains its text and selection, and the feedback is available in the editor for correction or retry

### Requirement: Deliver an operation result when eligible

Halo SHALL use predefined reasons and aggregate counts for passive outcomes. When capture or privacy suppresses presentation, the result SHALL remain pending until eligible, subject to same-key replacement. Halo SHALL announce each delivered result once and preserve selection, scroll position and keyboard focus.

#### Scenario: An outcome arrives while presenting

- **WHEN** a Library operation is refused during Hide While Presenting
- **THEN** Halo waits until presentation is eligible, then displays and announces the reason once without opening the notch, moving focus or displaying any file, folder or tag name

### Requirement: Feature toasts through one presenter

A feature outside the notice catalog, such as Ask or meetings, SHALL post transient feedback through the shared toast with a key, predefined copy and counts, and at most two actions. Each action SHALL run only from the live toast, at most once, and only while the feature accepts it. The toast SHALL follow the rules of Halo's own notices and SHALL never carry transcript text, a file path, clipboard contents or a raw error.

#### Scenario: A stopped recording offers two choices

- **WHEN** a feature posts a toast with Resume and Delete
- **THEN** the toast shows both buttons, choosing one runs only that action once, and the toast closes

#### Scenario: The target is gone

- **WHEN** the owner chooses Open after the feature's item can no longer be opened
- **THEN** nothing runs and the toast stays until it expires or is dismissed

#### Scenario: A newer toast replaces it

- **WHEN** the feature posts a newer toast with the same key
- **THEN** the older toast's actions can no longer run

