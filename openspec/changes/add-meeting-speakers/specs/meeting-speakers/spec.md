# Meeting speakers

## Purpose

Show who said what in a meeting, on the Mac, and let the owner correct it.

## ADDED Requirements

### Requirement: Separate speakers in the final transcript
When the speaker model is installed, for a meeting that started with Tell speakers apart on or for which the owner chose Tell Speakers Apart, Halo SHALL label the lines of the call track, or of the microphone track in an in-person meeting, by speaker when it writes the final transcript. It SHALL run on the CPU and Neural Engine only and without any network request.

#### Scenario: Three people on a call
- **WHEN** the final transcript of a call with three other people is written
- **THEN** their lines read Speaker 1, Speaker 2 and Speaker 3 in the order they first spoke, and the owner's lines read Me

#### Scenario: One other person
- **WHEN** only one speaker is found
- **THEN** the lines read "Others" until that speaker is named

#### Scenario: A word nobody can place
- **WHEN** a line has no speaker within 500 ms
- **THEN** it reads "Others", or "In the room" in an in-person meeting, and no speaker is guessed

#### Scenario: No model, a failure or a very long meeting
- **WHEN** the model is missing, separation fails, or the track is longer than 4 hours
- **THEN** the transcript is written as before, without speakers

#### Scenario: An older meeting
- **WHEN** the owner downloads the model and redoes the transcript of a meeting recorded before that
- **THEN** no voices are compared until the owner presses Tell Speakers Apart for that meeting

### Requirement: Dictation first
Separation SHALL not start while a dictation or live meeting is open, and SHALL pause when one opens and go on after it. Cancelling the pass SHALL end it, also while it is paused.

#### Scenario: Dictation during separation
- **WHEN** the owner holds the dictation key while speakers are being separated
- **THEN** separation pauses, the dictation finishes in its usual time, and separation goes on one second after it

### Requirement: Name and correct speakers
Halo SHALL let the owner name a speaker, link a person from People, mark a speaker as Me, join two speakers, and move a line or a whole turn to another or a new speaker. Each change SHALL have Undo and Redo.

#### Scenario: Join two speakers
- **WHEN** the owner sets Speaker 3 as the same person as Jon
- **THEN** every line of Speaker 3 reads Jon, and Undo brings Speaker 3 back

#### Scenario: Move one line
- **WHEN** the owner moves a line from Speaker 2 to Jon
- **THEN** only that line changes

#### Scenario: Two people heard as one
- **WHEN** the owner moves a turn of Speaker 1 to New Speaker
- **THEN** that turn reads Speaker 2, can be named, and one Undo brings it back

#### Scenario: Join a speaker without a name
- **WHEN** the owner chooses Speaker 1 under Same Person As on Jon's row
- **THEN** the lines of both read Jon, and Speaker 1 stands under Jon's row with Separate

#### Scenario: Me in the room
- **WHEN** the owner marks Speaker 2 as Me in an in-person meeting where Speaker 1 was marked
- **THEN** the lines of Speaker 2 read Me, those of Speaker 1 read Speaker 1 again, and one Undo puts both back

#### Scenario: Add a person from the sheet
- **WHEN** the owner types a name nobody in People has and chooses to add it
- **THEN** the person is in People and linked to the speaker, and one Undo takes both back

#### Scenario: A person in Trash
- **WHEN** a linked person is moved to Trash
- **THEN** the lines read "Speaker N", Restore brings the name back, and a name typed meanwhile replaces the link

#### Scenario: A person called like a label
- **WHEN** a person in People is called "Me", "Others", "In the room" or "Speaker" with a number
- **THEN** no speaker can be linked to them, and no line ever shows that name as a speaker's

#### Scenario: An Undo that is no longer possible
- **WHEN** the owner undoes a moved line after Redo Final Transcript wrote the lines again
- **THEN** the transcript stays as it is and Halo says that the change cannot be undone

#### Scenario: A Redo that hears the same
- **WHEN** Redo Final Transcript finds every line, time and speaker as they were
- **THEN** no line is written, and Undo of a moved line still puts that line back

#### Scenario: Me is somebody else
- **WHEN** the owner chooses a person from People for the speaker marked as Me
- **THEN** the lines read that person's name, nobody is Me, and one Undo brings Me back

#### Scenario: A name that reads as a label
- **WHEN** the owner types "Me", "Others", "In the room" or "Speaker 2" (in any case) as a speaker's name, or a name with nothing that shows, and chooses Save
- **THEN** the Speakers sheet stays open, a line under that field says why, and nothing is saved, also when the label is typed with private-use or unassigned characters, U+FFFC or U+1D159, which may draw nothing ("Me" then U+F850 draws "Me"); a name in any script or with any accent, such as "Mẹ" or "塚本" with the compatibility ideograph U+FA10, is saved with the characters typed, without normalization

#### Scenario: What a saved name drops
- **WHEN** the owner saves a name
- **THEN** Halo keeps every other character as typed and removes only: format, control and other default-ignorable characters, except joiners and selectors that follow a character other than a space, and, in a name with a right-to-left letter, the direction marks (LRM, RLM, ALM) and isolates closed by a PDI (a name with no right-to-left letter keeps no direction mark or isolate); tag characters outside a well-formed emoji tag flag (U+1F3F4, one to seven tag letters or digits, then U+E007F); at the end of the name, a joiner, the Mongolian vowel separator, or a text or emoji selector after a character that is not an emoji (an emoji's selector, an ideographic variation selector and the free variation selectors stay); noncharacters; and a run of spaces at the very start or end, inside an isolate too, and all but one space of any other run, where a tab, a line break, the braille blank and the blank Hangul and Khitan fillers count as an ordinary space and the first space separator typed in the run, such as U+3000, is the one kept as typed (a kept direction mark or isolate does not split a run, and a run's space beside an isolate's edge is kept outside the isolate; the Ogham space mark, which draws a stroke, is kept as a character); text of only White_Space clears the name, and a zero-width space alone, or a name whose characters are only U+FFFC, U+1D159, or private-use or unassigned characters other than the Apple logo U+F8FF, is a name with nothing that shows

#### Scenario: A name that draws as a label
- **WHEN** the owner types a name with no right-to-left letter whose direction marks or isolates would draw it as a label, such as RLM followed by "2 Speaker", or RLM "e" RLM "M"
- **THEN** the marks are not saved, so no mark can reorder the name and it is saved and drawn as typed ("2 Speaker", "eM"), unless it holds a right-to-left number (below), and a label written between marks, such as RLM "Speaker 2" RLM, is refused like the label itself

#### Scenario: A right-to-left number before the word
- **WHEN** the owner types "speaker" with a right-to-left number (an N'Ko, Adlam or Arabic-Indic digit, or a historic number such as a Phoenician one) anywhere in it, such as the N'Ko digit two followed by " Speaker", which draws as "Speaker" then the number
- **THEN** it is refused, with a reason under the field that says it mixes "Speaker" with numbers, also where it draws as typed (an Arabic-Indic digit, a number inside the word); Hebrew or Arabic punctuation and other right-to-left characters that draw ink are accepted, with the direction marks dropped as above

#### Scenario: Redo Final Transcript
- **WHEN** the transcript is written again
- **THEN** names, links, joined speakers and moved lines stay with the speakers Halo finds again, and the name of a speaker it does not find again is removed

#### Scenario: Redo asks first
- **WHEN** the owner chooses Redo Final Transcript or Retry for a meeting in which a speaker has a name
- **THEN** Halo first asks "Write the final transcript again?" and says that names stay with the speakers it finds again and a name it cannot match is removed; Cancel changes nothing

#### Scenario: A person is forgotten
- **WHEN** the owner forgets a person who is linked to a speaker
- **THEN** the lines read "Speaker N", and neither the speaker nor the record of its changes holds the name. Summaries already written keep their words, as notes do

### Requirement: Names in summaries, tasks and Ask
Summaries, tasks, citations, export and Ask SHALL use a speaker's name once it is known. An unnamed speaker SHALL never own a task. In a meeting whose people were told apart, a task that names a person SHALL be theirs only when they are the next to speak after the one who asked and say yes, or when a person says of themself that they will do it. In every other case it SHALL have no owner, except that a request without a name can become the owner's when they say yes.

#### Scenario: A named person takes a task
- **WHEN** Jon says "I'll send the plan" and the speaker is named Jon
- **THEN** the suggested task has the owner Jon and its citation starts with "Jon:"

#### Scenario: Someone else in the room takes a task
- **WHEN** Jon says "I'll send the plan" in an in-person meeting where speakers were told apart
- **THEN** the suggested task belongs to Jon and never to Me

#### Scenario: An unnamed speaker takes a task
- **WHEN** Speaker 2 says "I'll send the plan"
- **THEN** the suggested task has no owner

#### Scenario: The person asked says yes
- **WHEN** Speaker 2 asks "Jon, could you send the plan?" or says "Jon will send the plan", and the next to speak is the speaker named Jon, who says "Sure"
- **THEN** the suggested task has the owner Jon

#### Scenario: Another voice answers
- **WHEN** Speaker 2 asks "Jon, could you send the plan?" and the next to speak is Cameron, the owner, a speaker without a name, or a line nobody could place, whatever they say ("Sure, I'll send it", "I'm on it", "Yes, please")
- **THEN** the suggested task has no owner, and no sentence of the summary says that Jon or Cameron will send it

#### Scenario: The person asked does not say yes
- **WHEN** Speaker 2 asks "Jon, could you draft the plan?" and Jon answers "When do you need it?" or "Cameron, could you?", or "Okay." and then "Sorry, I can't."
- **THEN** the suggested task has no owner

#### Scenario: The one who asks keeps other work
- **WHEN** Cameron says "Can you call the florist?" or "Jon can call the florist", then "I'll take care of the cake", and Jon says "Sure"
- **THEN** the florist is not Cameron's, and no sentence of the summary says that Cameron will call the florist; after "Jon, could you call the florist?" it is Jon's

#### Scenario: The yes is to something newer
- **WHEN** Speaker 2 asks "Jon, could you draft the plan?", goes on with "Or should Cameron do it?", "Is the venue booked?" or "Sorry, I mean Cameron", and Jon says "Yes"
- **THEN** the suggested task has no owner

#### Scenario: The person asked leaves it to somebody else or takes it back
- **WHEN** Speaker 2 asks "Jon, could you draft the plan?" and Jon answers "Sure, Cameron can do it" or "I'll ask Cameron", or says "Okay" and soon after "Sorry, I can't", or Speaker 2 then says "Actually, never mind"
- **THEN** the suggested task has no owner

#### Scenario: Somebody passes the work on
- **WHEN** Cameron says "I'll ask finance to draft the plan"
- **THEN** the suggested task has no owner

#### Scenario: A request without a name
- **WHEN** Speaker 2 asks "Could you draft the plan?" and Cameron answers "Sure", "I'll draft it" or "I can send you the numbers"
- **THEN** the suggested task has no owner; when the owner of the Mac is the one who answers "Sure", it is theirs

#### Scenario: Two people are asked in a row
- **WHEN** Speaker 2 says "Jon, could you draft the plan?" and then "Cameron, please book the venue", both have a speaker, and Cameron answers "Sure"
- **THEN** the venue is Cameron's and the plan has no owner

#### Scenario: Two people come up for one task
- **WHEN** Speaker 2 says "Jon will send the plan" and Cameron, now or later, says "I'll send the plan"
- **THEN** the suggested task has no owner

#### Scenario: Nobody was told apart
- **WHEN** the same words are said in a meeting without separated speakers
- **THEN** every task has the owner it had before speakers were added

#### Scenario: A name given after the summary
- **WHEN** a speaker is named, linked, joined or a line is moved after a summary was written
- **THEN** the page offers to summarize again, and Undo of that change takes the offer back; a summary of a meeting without speakers is not affected

#### Scenario: A question about what a person said
- **WHEN** the owner asks "What did Jon say about the budget?"
- **THEN** the passage the model reads has "Jon:" in front of Jon's words, also when it comes from the search index, and a citation quotes the words alone

### Requirement: People are told
When separation is on, the reminder at the start of a recording, the first-use page and the copied message SHALL say that Halo tells speakers apart by their voices.

#### Scenario: Start of a recording
- **WHEN** a recording starts with separation on and reminders on
- **THEN** the reminder says that Halo tells speakers apart by their voices

### Requirement: Nothing about a voice is kept
Halo SHALL drop the voice summaries it compares when the transcript is written. They SHALL not cross a process boundary, be stored or be logged.

#### Scenario: After the pass
- **WHEN** the final transcript has been written
- **THEN** the library, the service's replies and the logs hold no voice summary
