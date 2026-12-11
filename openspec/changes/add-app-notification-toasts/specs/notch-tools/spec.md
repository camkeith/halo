## MODIFIED Requirements

### Requirement: The status figure

An open dial or hub MAY show the model download percentage, updated at most once a second. The status figure SHALL show no transient or previously dismissed notice.

#### Scenario: Download in progress

- **WHEN** Parakeet Ultra is 62 percent downloaded and the dial is open
- **THEN** the band shows "62%" and its download action can post a toast

### Requirement: Pinned keys

While the dial is pinned, Halo SHALL register Esc, the four arrows and Return as session hot keys and unregister them when it unpins. The arrows SHALL move the focus ring across enabled slots and into shelf rows, skipping empty slots, and Return SHALL activate the focused control. Any other key SHALL reach the frontmost app and unpin the dial. A toast SHALL preserve the pinned state and its current keyboard controls.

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
