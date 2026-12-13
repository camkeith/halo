## MODIFIED Requirements

### Requirement: Ledger day headers and shared facts

Day headers SHALL read "Today", "Yesterday" or the weekday on the leading edge and the short date ("Fri, Dec 4", with the year only when it is not this year) in Martian Mono on the trailing edge. A day whose local calendar interval ends at the start of Today SHALL read "Yesterday", including when a daylight-saving transition skips local midnight. A dictation's facts SHALL be built by one rule for every list, so the same dictation reads the same in each.

#### Scenario: Fineness on Home
- **WHEN** a dictation the cleanup changed (96% your words) is shown in Home Timeline and in the Dictations list with fineness shown
- **THEN** both rows show "96% your words" under its length on the right

#### Scenario: Yesterday at a skipped midnight
- **WHEN** a user in America/Sao_Paulo views the Timeline at noon on November 4, 2018
- **THEN** November 4 reads "Today", November 3 reads "Yesterday", and November 2 reads "Friday"
