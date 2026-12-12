## MODIFIED Requirements

### Requirement: The status figure

An open dial or hub MAY show the model download percentage, updated at most once a second. The status figure SHALL show no transient or previously dismissed notice.

#### Scenario: Download in progress

- **WHEN** Parakeet Ultra is 62 percent downloaded and the dial is open
- **THEN** the band shows "62%" and its download action can post a toast

#### Scenario: A download refresh starts late

- **WHEN** the download refresh task starts after its deadline while the dial is still open
- **THEN** the dial reads progress once on that wake and schedules the next refresh one second after the actual read

### Requirement: Fixed slots

The controls row SHALL have eight fixed slots at the same x positions and the same y (T + 8) in every layout: 1 primary (Start, or Insert while capturing), 2 Paste, 3 Copy, 4 Paste as Spoken, 5 Dictations or Recent, 6 Microphone, 7 Cancel or Don't insert, and 8 More. Toast actions and dismissal SHALL stay on the toast. A control that does not apply SHALL leave its slot empty and reserved.

#### Scenario: Push-to-talk shows no Pause

- **WHEN** the dial is open during a push-to-talk hold
- **THEN** slot 1 is empty, there is no Pause, Microphone is disabled with "Change the microphone after this dictation", and Cancel and More are present

#### Scenario: Swap keeps positions

- **WHEN** the dial swaps from rest to the capturing layout under a still pointer
- **THEN** every remaining control keeps its x and y, and clicks are ignored for 300 ms

### Requirement: Finding the dial

After the first dictation that ends in Ready on the notch, outside presenting, hidden and full-screen states, Halo SHALL show the tip once "Point here for Paste, Copy and more." with "Or press <Show Halo Controls chord>." Settings › Dictation › Notch SHALL carry the same words.

#### Scenario: First notch dictation

- **WHEN** a new user's first dictation is inserted while the notch draws it
- **THEN** the tip appears as a toast for 4 s at the Standard setting, and later dictations do not show it

### Requirement: Hide While Presenting state

While Hide While Presenting is on, the status item SHALL show its template image with an `eye.slash` badge, and More and the status menu SHALL show the mode checked. Turning the mode on or off SHALL post one VoiceOver announcement ("Halo hidden while presenting" or "Halo showing again"); turning it off SHALL post the C2 confirmation toast "Halo is showing again." under the notice settings.

#### Scenario: Chord turns it off

- **WHEN** Hide While Presenting is on and the user presses its chord
- **THEN** the toast says "Halo is showing again.", the status item returns to its normal image, and VoiceOver hears "Halo showing again"

## ADDED Requirements

### Requirement: Keyboard controls while the dial is pinned

While the dial is pinned, Halo SHALL register Esc, the four arrows and Return as session hot keys and unregister them when it unpins. The dial SHALL use no consuming keyboard tap. The arrows SHALL move the `border-hc-dark` focus ring across enabled slots and into shelf rows, skipping empty slots, and Return SHALL activate the focused control. Any other key SHALL reach the frontmost app and unpin the dial. A toast SHALL preserve the pinned state and its current keyboard controls.

#### Scenario: Keyboard through the dial

- **WHEN** the dial is pinned over TextEdit and the user presses the right arrow twice and Return
- **THEN** focus moves to slot 3 and Copy runs

#### Scenario: Any other key

- **WHEN** the user types a letter while the dial is pinned
- **THEN** the letter reaches TextEdit and the dial closes

#### Scenario: Nothing registered after unpinning

- **WHEN** the pinned dial closes
- **THEN** no arrow or Return hot key is registered, and Esc is registered only if a dictation is in progress

#### Scenario: A toast arrives while the dial is pinned

- **WHEN** a background toast appears while a dial control is focused
- **THEN** the dial stays pinned, the same control keeps focus, and the arrow keys and Return still control the dial

## REMOVED Requirements

### Requirement: Pinned keys

**Reason**: Notice delivery no longer replaces a pinned dial or releases its keys.
**Migration**: See "Keyboard controls while the dial is pinned" for navigation, activation and key release.
