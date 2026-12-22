# Spec Delta: dictation-languages

## ADDED Requirements

### Requirement: More than one language
The owner SHALL be able to add dictation languages to their main language and remove them. With only a main language, the menus, the bar and the notch SHALL look and work as before.

#### Scenario: One language
- **WHEN** no language was added
- **THEN** the Language menu lists every language, choosing one changes the main language, and no language code is shown

#### Scenario: A new main language
- **WHEN** the main language is English, Spanish was added, and the owner makes Spanish the main language
- **THEN** English stays in the list

#### Scenario: Removing a language
- **WHEN** the owner removes Spanish from their languages
- **THEN** apps remembered as Spanish use the main language

### Requirement: Remembered per app
With two or more languages, choosing one from the Halo menu, the notch or the Switch language shortcut SHALL apply to the app in front and be remembered for it, with Undo. Other apps SHALL keep theirs. Halo SHALL NOT guess the language from speech.

#### Scenario: Spanish in one app
- **WHEN** the owner chooses Spanish while WhatsApp is in front
- **THEN** later dictations into WhatsApp are written in Spanish, also after a restart, and other apps use the main language

#### Scenario: Undo
- **WHEN** the owner chooses Undo in the notice
- **THEN** the app's earlier language is back

#### Scenario: Back to the main language
- **WHEN** the owner chooses the main language for that app
- **THEN** the app follows the main language again, also when the main language changes

#### Scenario: Switching while dictating
- **WHEN** the owner switches during a dictation
- **THEN** that dictation keeps its language, the next one uses the new one, and the notice says so

#### Scenario: A language that cannot run yet
- **WHEN** the app's language has no ready speech engine
- **THEN** Halo gives the same notice it gives today for the main language

### Requirement: Show the language in use
With two or more languages, the floating bar and the notch SHALL show the dictation's language as a two-letter code, and VoiceOver SHALL say its name. The code SHALL NOT replace a notice that there is no text field or no microphone input.

#### Scenario: Listening in Spanish
- **WHEN** a dictation starts in an app remembered as Spanish
- **THEN** the bar shows "ES" and VoiceOver reads "Listening, Spanish"

### Requirement: See and change remembered languages
Settings SHALL list each app with a remembered language, and let the owner change or remove it.

#### Scenario: Forget an app
- **WHEN** the owner removes an app's row
- **THEN** that app uses the main language
