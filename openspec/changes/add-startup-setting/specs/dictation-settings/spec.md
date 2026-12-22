# Spec Delta: dictation-settings

## MODIFIED Requirements

### Requirement: Open at login
The General pane SHALL show "Open Halo at login", bound to `SMAppService.mainApp`, with an approval line and "Open Login Items Settings" when macOS reports that approval is required, and a line with the same button when macOS refused the last change. The Complete step of onboarding SHALL show the same choice as a checkbox that starts as macOS reports it. Halo SHALL register or unregister only when the user changes one of these controls. When macOS opens Halo as a login item, Halo SHALL start without opening its window unless setup is unfinished or the Terms need acceptance. The pane SHALL say that Halo keeps running through sleep and that quitting stops the dictation keys. Test hosts and snapshot runs SHALL NOT register.

#### Scenario: Finishing setup without choosing
- **WHEN** the user finishes onboarding for the first time and leaves the checkbox alone
- **THEN** Halo is not registered to open at login

#### Scenario: Choosing it on Complete
- **WHEN** the user checks "Open Halo at login" and presses Open Halo
- **THEN** Halo is registered and the General toggle is on

#### Scenario: Login launch
- **WHEN** macOS opens Halo as a login item, setup is complete and the Terms are accepted
- **THEN** no window opens, the menu bar item shows and the dictation keys work

#### Scenario: Login launch with setup unfinished
- **WHEN** macOS opens Halo as a login item and setup is not complete
- **THEN** the onboarding window opens at the saved step

#### Scenario: macOS refuses
- **WHEN** registering fails
- **THEN** the toggle shows the status macOS reports, with "macOS couldn't change this setting. Try it in Login Items." and Open Login Items Settings

#### Scenario: macOS refuses the choice made on Complete
- **WHEN** the user checks "Open Halo at login" on Complete, presses Open Halo and macOS refuses
- **THEN** Halo opens as usual, and General shows the same line and button until the user changes the toggle or Login Items reports Halo as asked
- **AND** once Login Items has reported it, turning Halo off there again shows no such line

#### Scenario: Changed in Login Items
- **WHEN** the user turns Halo on or off in Login Items and comes back to an open Settings window
- **THEN** the toggle shows the new status
