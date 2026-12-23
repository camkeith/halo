# Spec Delta: legal-pages

## Purpose

Brings the Terms of Service and the Privacy Policy up to date with what `develop` ships, adds the standard terms they lacked, and adds forward-compatible provisions for voiceprints, meetings and the agent.

## ADDED Requirements

### Requirement: Terms of Service: arbitration notice
The Terms of Service SHALL open with a bold notice that, for users of the Halo app, most disputes go to binding individual arbitration, that class actions and jury trials are waived, and that the user can opt out within 30 days after first agreeing in Halo, followed by a link to the Disputes and arbitration section.

#### Scenario: Notice at the top
- **WHEN** the first paragraphs of `docs/legal/terms.md` are read
- **THEN** a bold sentence starting "If you use the Halo app" names arbitration, the class action and jury waiver and the 30-day opt-out after first agreeing in Halo, and the next sentence links to `terms.md#disputes-and-arbitration`

### Requirement: Terms of Service: summary
The Terms of Service SHALL follow the arbitration notice with a Summary section in plain words that says it does not replace the full terms, and that covers the personal permission and the license for businesses and other organizations, that Halo runs on the Mac and we do not receive what is dictated, the user's consent duties for recordings and voiceprints, that output can be wrong, the warranty disclaimer and liability limit, and arbitration with its 30-day opt-out.

#### Scenario: Summary first
- **WHEN** `docs/legal/terms.md` is read from the top
- **THEN** the first `## ` heading is Summary, and its list names the PolyForm Small Business License 1.0.0, consent, arbitration and the 30-day opt-out

#### Scenario: Summary names no account, telemetry or fingerprinting
- **WHEN** the Summary is read
- **THEN** it says Halo has no account and no telemetry, that neither Halo nor this website fingerprints a Mac or browser, and links to `terms.md#your-mac-and-your-data`

### Requirement: Terms of Service: arbitration agreement
Disputes and arbitration SHALL provide 60 days of informal resolution (notice complete 10 days after the notice issue if we have not replied), then binding individual arbitration between the user and "we" (see who arbitrates), administered by the AAA under its Consumer Arbitration Rules for individuals and small businesses and its Commercial Arbitration Rules otherwise, governed by the Federal Arbitration Act, with one arbitrator and fees as the AAA rules assign them.

#### Scenario: Arbitration terms present
- **WHEN** the Disputes and arbitration section is read
- **THEN** it names the American Arbitration Association, the Consumer Arbitration Rules and the Federal Arbitration Act, says how to send a notice of dispute, and defines "we" and "us" for that section

#### Scenario: Consumer Rules and fees for individuals and small businesses
- **WHEN** Binding individual arbitration is read
- **THEN** the Consumer Arbitration Rules cover any individual, including a sole proprietor, and anyone using Halo for an organization that qualifies as a small business under the PolyForm Small Business License 1.0.0, and if the AAA applies its Commercial Arbitration Rules to such a claimant, CSK Venture Holdings, Inc. pays every filing, administration and arbitrator fee above the Consumer Rules filing fee

### Requirement: Terms of Service: who arbitrates
In Disputes and arbitration, "we" and "us" SHALL mean CSK Venture Holdings, Inc., its affiliates, and their officers, directors, employees and agents, for claims by or against any of them, never licensors or authors of included code. CSK Venture Holdings, Inc. SHALL pay every fee assigned to the business. The class and jury waivers SHALL bind "you and we" both ways.

#### Scenario: Mutual and narrow
- **WHEN** Disputes and arbitration is read
- **THEN** it defines "we" as above, says CSK Venture Holdings, Inc. pays every business fee, and neither waiver names the Halo parties

### Requirement: Terms of Service: delegation and fallback forum
The arbitration section SHALL delegate questions of scope and enforceability to the arbitrator, except that a court decides whether the class waiver can be enforced, disputes about Many similar claims and whether a claim seeks public injunctive relief. It SHALL name a fallback if the AAA cannot or will not administer: another agreed provider, or an arbitrator appointed by a court under 9 U.S.C. section 5.

#### Scenario: Delegation and fallback
- **WHEN** the Binding individual arbitration subsection is read
- **THEN** it lists the three questions a court decides and names 9 U.S.C. section 5

### Requirement: Terms of Service: fees without the AAA
In an arbitration the AAA does not administer, the AAA's rules and fee schedule that would have applied SHALL still decide who pays which fees, and the user SHALL never pay more in arbitration fees than under them.

#### Scenario: Fee protection in the fallback
- **WHEN** the Binding individual arbitration subsection is read
- **THEN** the fallback paragraph keeps the AAA fee rules and caps the user's arbitration fees at what they would have paid under them

### Requirement: Terms of Service: carve-outs and opt-out
The Disputes and arbitration section SHALL contain mutual court carve-outs (small claims, interim injunctions and infringement claims only), public injunctive relief decided by a court, and a 30-day opt-out by written notice. Opting out SHALL end both parties' duty to arbitrate and the class action and jury waivers, and SHALL keep informal resolution.

#### Scenario: Court carve-outs
- **WHEN** What arbitration does not cover and Informal resolution first are read
- **THEN** either party may use small claims court, may ask a court for a temporary restraining order or preliminary injunction until an arbitrator decides, and may bring in court an individual claim of infringement or misappropriation of copyrights, trademarks, trade secrets or patents; every other claim, including a license claim that is not infringement, is arbitrated; and the 60-day informal step does not apply to a temporary restraining order or preliminary injunction

#### Scenario: Opt-out
- **WHEN** the Opting out subsection is read
- **THEN** it runs the 30-day window only from the day the user first agrees in Halo (Get Started, Download Later, or Agree on a Terms sheet) to terms that include the section, with no window based on website use; accepts any written notice that identifies the user; says the opt-out takes effect when sent whether or not we reply; gives the issue title "Arbitration opt-out"; says the issue is public and says no other personal information should be posted

#### Scenario: Effect of opting out
- **WHEN** the Opting out subsection and the Summary are read
- **THEN** both say that after an opt-out neither party can require arbitration and the class action and jury waivers do not apply, and Opting out says informal resolution still applies

### Requirement: Terms of Service: class action and jury waivers
The Disputes and arbitration section SHALL contain a bold class action waiver that excepts the batching in Many similar claims, and a separate bold jury waiver that applies only to claims that proceed in court and only where the law allows it. A claim whose class action waiver cannot be enforced SHALL be decided by a court and never as a class arbitration. The delegation clause and that rule SHALL name only the class action waiver.

#### Scenario: Two waivers named apart
- **WHEN** the No class actions and no jury subsection, the delegation clause and If part of this section is unenforceable are read
- **THEN** the class action waiver and the jury waiver are separate sentences, the jury waiver is limited to claims in court where the law allows it, and the delegation clause and the unenforceability rule say "the class action waiver"

### Requirement: Terms of Service: mass arbitration and changes
The Disputes and arbitration section SHALL apply the AAA Mass Arbitration Supplementary Rules and its mass-arbitration fee schedule to 25 or more substantially similar demands brought with coordinated counsel, in batches of up to 50 with one arbitrator each, formed promptly and proceeding at the same time, with each claim in a batch decided on its own facts with a separate award, filing stopping the time limits and a court deciding disputes about the paragraph.

#### Scenario: Batching
- **WHEN** the Many similar claims subsection is read
- **THEN** it names the Mass Arbitration Supplementary Rules, the threshold of 25, batches of up to 50 that proceed at the same time, a separate award for each claimant, that batching never makes a proceeding a class, collective or representative one, and sets no fee of its own

### Requirement: Terms of Service: changes to the arbitration section
Any change to the arbitration section SHALL apply to the user only from the day they agree to a version of Halo that includes it, never by website use or an effective date alone, SHALL be rejectable within 30 days after that day, and SHALL never apply to a dispute that arose, or a claim filed or known to either party, before then. A version of Halo with any change to that section SHALL ask the user to agree.

#### Scenario: Accrued claims
- **WHEN** the Changes to this section subsection is read
- **THEN** it covers any change, not only a material one, gives the 30-day rejection from the day the change first applies, and excludes disputes that arose and claims filed or known before the change

### Requirement: Terms of Service: governing law and outside the United States
The Terms of Service SHALL choose Delaware law, with the Federal Arbitration Act for the arbitration section, and SHALL keep the mandatory consumer rights of users in the EU, the UK and similar countries, for whom the arbitration section and the Delaware choice do not apply where their law forbids it.

#### Scenario: Consumer rights kept
- **WHEN** the section for users outside the United States is read
- **THEN** it says nothing in the terms takes away rights a contract cannot take away, and that such users may bring a claim where they live

### Requirement: Terms of Service: courts and home-state protections
The Terms of Service SHALL let a claim that is not arbitrated be brought only in the courts for the county where the user lives or in Delaware, whoever brings it; we SHALL bring one against an individual who uses Halo or the website for personal purposes only in the courts for that user's county; and the choice of law SHALL NOT take away a United States consumer's home-state protections that a contract cannot waive.

#### Scenario: Courts for claims that are not arbitrated
- **WHEN** the Governing law and courts section is read
- **THEN** it names the courts for the county where the user lives and the courts in Delaware, and says the choice of law does not take away a home-state protection that a contract cannot waive

### Requirement: Terms of Service: liability, indemnity and use limits
The Terms of Service SHALL include a bold warranty disclaimer, a bold liability exclusion and a cap of the greater of 12 months of payments or 50 US dollars, an indemnification section that does not cover claims caused by a defect in Halo or by our negligence, willful misconduct or breach, a high-risk use line, a minimum age of 13, export and sanctions, feedback, and an Ownership section.

#### Scenario: Indemnity limit
- **WHEN** the Indemnification section is read
- **THEN** it says the user does not defend or indemnify the Halo parties for a claim to the extent it is caused by a defect in Halo, by our negligence or willful misconduct, or by our breach of these terms

#### Scenario: Cap
- **WHEN** the Limitation of liability section is read
- **THEN** it states the cap, excludes fraud, gross negligence, willful misconduct and death or personal injury caused by negligence, says it does not limit liability that the law does not allow to be limited, names the sections limited for New Jersey residents, and does not say that some limits "may not apply" without naming them

### Requirement: Terms of Service: the Halo parties
The Terms of Service SHALL define "the Halo parties" once (CSK Venture Holdings, Inc., its affiliates, their officers, directors, employees, agents and licensors, and the contributors of code or content in Halo) and use that term for the liability exclusion, the cap, the indemnity and the third-party rights. Disputes and arbitration SHALL NOT use it.

#### Scenario: Protected parties
- **WHEN** Limitation of liability, Indemnification and No third-party rights are read
- **THEN** each names the Halo parties, and Agreement and scope defines them

### Requirement: Terms of Service: ownership
The Terms of Service SHALL have an Ownership section that says who owns Halo, its source code and this website, claims no ownership of the Halo name or mark, reserves every right not granted, keeps the brand rule, and says what the user creates is theirs. Termination SHALL list it among the surviving sections.

#### Scenario: Ownership
- **WHEN** the Ownership section is read
- **THEN** it says CSK Venture Holdings, Inc. and its licensors own Halo, its source code and this website, does not claim to own the Halo name or mark, that rights not granted are kept, and that what the user creates is theirs

### Requirement: Terms of Service: termination, changes and general terms
The Terms of Service SHALL list every section that survives termination by its heading, promise notice of a material change at least 30 days ahead unless the law requires sooner or it only covers a new feature, and include entire agreement, severability, no waiver, assignment, events beyond control, no third-party rights and headings.

#### Scenario: Survival list
- **WHEN** the Termination section is compared with the headings of `docs/legal/terms.md`
- **THEN** every section it names exists as a `## ` heading

### Requirement: Terms of Service: termination and the licenses
A breach of the Terms SHALL end only the personal-use permission, and the Terms SHALL say that a PolyForm Small Business license or a separate commercial license ends only as that license says.

#### Scenario: Licenses end on their own terms
- **WHEN** the Termination section is read
- **THEN** it says the personal-use permission ends on breach and that the PolyForm Small Business License 1.0.0 or a commercial license ends only as that license says

### Requirement: Terms of Service: which version applies
A change to the Terms SHALL apply to the website from its date and to versions of Halo released on or after it. The terms published with an earlier version SHALL keep applying to that version until a newer one is installed, and continued use SHALL NOT by itself bind the user to changed terms.

#### Scenario: No continued-use binding
- **WHEN** the Changes to these terms section is read
- **THEN** it does not say that continuing to use Halo binds the user to new terms, and says materially changed terms apply to Halo only after the user agrees to them in Halo, without claiming that a screen for that exists

### Requirement: Terms of Service: biometric duties
The Terms of Service SHALL say that this build recognizes no speakers and creates no voiceprints, define a voiceprint, name the Illinois Biometric Information Privacy Act, Texas Business and Commerce Code section 503.001, Washington RCW 19.375, Colorado Revised Statutes section 6-1-1314 and GDPR Article 9, and require a user who creates voiceprints of others to obtain consent, never identify people secretly, delete on withdrawal and never sell one.

#### Scenario: Forward-compatible wording
- **WHEN** the voice recognition section of the Terms is read on a build without voice recognition
- **THEN** it says the feature is not in this build, and every duty about it follows "If you use features that"

#### Scenario: Telling speakers apart
- **WHEN** the voice recognition section of the Terms is read
- **THEN** it says that what Halo compares to tell speakers apart within one recording stays on the Mac and is not kept after the transcript is written, and that where laws treat those comparisons as biometric data, the user's notice and consent must cover them, in writing where the law requires it, before Halo records that conversation

#### Scenario: Possessor duties passed to the user
- **WHEN** the list of duties for voiceprints of other people is read
- **THEN** it requires the user to make public their own written retention and destruction policy where a law requires whoever has a voiceprint to do so, and to protect the voiceprints they keep with reasonable care

### Requirement: Terms of Service: voiceprint consent, deletion and disclosure
The user's voiceprint duties SHALL require the agreement of a parent or legal guardian for anyone under 18 or under the age of majority where they live, or anyone who cannot agree for themselves, deletion with Halo's delete control when the person withdraws consent, when the voiceprint is no longer needed or when the law requires it, and no sharing or disclosure without that person's agreement or a legal requirement.

#### Scenario: Guardian, deletion and disclosure
- **WHEN** the list of voiceprint duties in the Terms is read
- **THEN** it names a parent or legal guardian, the three deletion triggers with the delete control, and a ban on sharing or disclosing a voiceprint as well as selling it

### Requirement: Terms of Service: recording duties
The Recording and consent section SHALL say that the user is responsible for notice and consent before recording others, that some places require everyone's consent, and that Halo's consent reminders, when a release has them, do not replace that duty.

#### Scenario: Recording consent
- **WHEN** the Recording and consent section is read
- **THEN** it says some places require everyone's consent before a conversation is recorded, and that reminders are not legal advice

### Requirement: Terms of Service: agent actions and outside services
The Terms of Service SHALL say that the user is responsible for actions they allow or approve the agent or a connected tool to take, that actions leaving the Mac may not be undoable, that connected tools run under their own terms, and SHALL name Hugging Face, GitHub, Exa and SearXNG instances as outside services it is not responsible for, and Amazon Web Services as the service provider that serves this website for us.

#### Scenario: Effects outside the Mac
- **WHEN** the agent section of the Terms is read
- **THEN** it says actions that leave the Mac may not be undoable and asks the user to check them before approving

#### Scenario: Ask in this build
- **WHEN** Agent actions and connected tools is read
- **THEN** it says Ask in this build only reads the library, connects to no tools or servers, and sends only the public query the user approves to the web search provider the user set up

### Requirement: Privacy Policy: voice and biometric data
The Privacy Policy SHALL define a voiceprint and say that this build creates none and keeps no summary of how a speaker sounds. Under Planned for later releases it SHALL say voiceprints are created only by the user's choice, used only for recognition, kept only on the Mac (see the storage requirement below), never sent, included in an export or given to Ask or a connected tool, never sold or shared, and deletable per person or all at once.

#### Scenario: Current build
- **WHEN** the Voice and biometric data section is read
- **THEN** it says this build creates no voiceprints and links to the planned design

#### Scenario: Voiceprints excluded from export and tools
- **WHEN** the Only on your Mac bullet and the export plan in Planned for later releases are read
- **THEN** they say an export never includes voiceprints and Halo never gives one to Ask or a connected tool, so the export change and the agent change must leave the voiceprint table out of what they read and write

#### Scenario: Consent for a child
- **WHEN** the Notice and consent first bullet and the Children section are read
- **THEN** they say a voiceprint of anyone under 18, or under the age of majority where they live, a Halo user or another person, needs the agreement of their parent or legal guardian, matching the Terms' voiceprint duties, and Children says voice recognition is not in this build

### Requirement: Privacy Policy: voiceprint storage outside backups
The planned voice recognition part SHALL say voiceprints are kept in their own encrypted files beside the library, each with its own key held in the library, and marked so that Time Machine leaves them out of backups, like dictation audio. It SHALL NOT say they are excluded from backups without that qualification, and Retention SHALL say a local snapshot (up to 24 hours) or a backup app that ignores the mark can still hold a deleted voiceprint, encrypted.

#### Scenario: No voiceprint in a backup
- **WHEN** the Only on your Mac bullet is read
- **THEN** it says voiceprint files have their own keys and are marked so that Time Machine leaves them out of backups, and the Terms say the same

### Requirement: Privacy Policy: voiceprint retention schedule
The planned voice recognition part SHALL destroy a voiceprint on the earliest of the user deleting it, deleting the person, turning recognition off for that person, or one year after the later of the day the voiceprint was made and the last recording in which Halo recognized that person. It SHALL say an expired voiceprint is never used, when Halo checks, what happens while Halo is not opened, and that deleting a voiceprint deletes its key and its file.

#### Scenario: Retention and destruction schedule
- **WHEN** the voice recognition part of the Privacy Policy is read
- **THEN** it gives each trigger above and the one-year outer limit

### Requirement: Privacy Policy: retention schedule matches the Terms
The planned voiceprint retention bullet SHALL repeat the Terms' earlier destruction duties (the person withdraws consent, the voiceprint is no longer needed to recognize them, the law requires it) so that the written schedule and the Terms agree.

#### Scenario: Earlier destruction
- **WHEN** the Retention bullet under Voice recognition is read
- **THEN** it names consent withdrawn, no longer needed and required by law, and says Halo would delete one person's voiceprint in one step

### Requirement: Privacy Policy: voiceprint notice and speaker separation
The planned voice recognition part SHALL require a notice and consent screen before any voiceprint is made, SHALL say that per-meeting speaker comparisons are not kept after the final transcript, and SHALL say the section is the written public voiceprint policy.

#### Scenario: Notice first
- **WHEN** the voice recognition part of the Privacy Policy is read
- **THEN** its first bullet is the notice and consent screen, and it has the speaker-separation bullet and the written-policy sentence, which covers both voiceprints and the per-meeting voice summaries and says it will be public before voice recognition or speaker separation is released

### Requirement: Privacy Policy: exact current build and one Planned section
Every section of the Privacy Policy except "Planned for later releases" SHALL describe only what `develop` ships at the merge of this change, which includes the changes merged before it by the fixed order in design.md D8. The Planned section SHALL say nothing in it is in this build and that each later change moves its part into the sections above. Diagnostics SHALL be described as Copy Report to the clipboard, not as a file export.

#### Scenario: No unshipped feature described as current
- **WHEN** each section before "Planned for later releases" is compared with `develop` at the merge
- **THEN** every statement is true of it, and voiceprints, speaker separation, meeting summaries, the agent, background recording, update checks and export appear only in the Planned section or as not in this build

#### Scenario: Merged features described as current
- **WHEN** the sections before "Planned for later releases" are read, after `add-ask`, `add-meeting-capture`, `add-notes-editor`, `add-speech-timing` and `add-trash-everywhere` have merged
- **THEN** they describe meeting recording (the two tracks, Meeting audio and Calendar permissions, the consent reminders, the two audio windows and meeting Trash), notes (versions, attachments, Today's note, remote images only on Load and never while Offline is on, the Apple text services switch, note Trash and version history), Ask (chats and attachments in the library, replies on the Mac, Keep chats, chat Trash, and web search only after a provider is set up and the exact query approved, with the Exa key in the login keychain) the speech timing fields kept with each dictation, and Trash for dictations (Put Back, the 30 days or the earlier Keep dictations time, Delete Immediately, Delete Now, Empty Trash and Erase Immediately)

### Requirement: Privacy Policy: never-kept data and no fingerprinting
The Privacy Policy SHALL list what Halo never keeps or sends, and SHALL say Halo does not fingerprint the Mac or the browser and that the website runs no fingerprinting.

#### Scenario: Never-kept list
- **WHEN** What Halo never collects is read
- **THEN** it lists keystrokes in other apps (password fields included; what the user types in Halo's own notes and Ask is saved as that note or chat), the screen, window titles, page addresses and other apps' text (except as Context read allows), location, contacts, reminders, calendars (except the title, identifier and date of the event a recorded meeting happened during or that started within 10 minutes of it, the Calendar History the user connects, and, in preferences, the name and identifiers of each hidden calendar), the Mac's hardware identifier, advertising identifiers or a fingerprint, analytics and crash reports

#### Scenario: No fingerprinting
- **WHEN** the Privacy Policy is searched for "fingerprint"
- **THEN** it says Halo does not fingerprint the Mac or the browser and that the website runs no fingerprinting

#### Scenario: Every device fact listed
- **WHEN** Facts Halo reads about your Mac is compared with the code on `develop`
- **THEN** it lists every device fact Halo reads (the hardware identifier, the model and display geometry, the chip name, free disk space, the macOS version, the keyboard layout and input method, Reduce Motion and Increase Contrast, Low Power Mode, the power source, the time since the keyboard, mouse or trackpad was last used, the lid state, whether a menu is open on screen and, at the notch and at each app switch, space change, wake, unlock and display change, whether the frontmost app's window is full screen and the size and position of the windows on screen, memory size and processor cores, the free memory (for the Models fit line and while a language model loads or runs), while a language model runs the graphics processor's working set, memory pressure and thermal state, the connected microphones, which apps use the microphone and the speakers, the installed speech languages and voices, the preferred languages (to read text in an Ask image), whether FileVault is on, whether sound plays through speakers or headphones (when an app starts or stops using audio and while a meeting records), and the Globe key, Secure Input and clipboard privacy states), says that only the chosen microphone, the call app's name and the times a meeting played through speakers (kept with that meeting), a language model's measured speed and the language model service's last exit reason are saved in the library or preferences and that the logs, which stay on the Mac, hold only codes and numbers derived from some facts, that the macOS version is the only one that leaves the Mac, in the standard request details of a model download, an approved Ask web search or a loaded note image (the last two also listing the preferred languages and region), names the codes Copy Report holds, and names the codes the logs contain

### Requirement: Terms of Service: reads of other apps' text
The Terms SHALL say under Your Mac and your data that Halo reads text in the app being dictated into, on the Mac only, and keeps it only as the Privacy Policy describes.

#### Scenario: Terms name reads of other apps' text
- **WHEN** the Terms' Summary and Your Mac and your data are read
- **THEN** the Summary says Halo reads some text in the app the user dictates into, on the Mac only, and Your Mac and your data names the field, the window title, the text around the cursor, names in the conversation on screen, Teach Halo's selection or clipboard read and the clipboard copy made while typing

### Requirement: Reads outside a dictation named
The Privacy Policy SHALL name the reads Halo makes outside a dictation: the notch's pointer, window and full-screen checks, and the app-switch reads.

#### Scenario: Reads outside a dictation
- **WHEN** the Privacy Policy's Permissions Halo asks for and Context read paragraphs are read
- **THEN** the Accessibility purpose names the full-screen check at the notch and at each app switch, space change, wake, unlock and display change, and the accessibility role read when a Chrome-based or Electron app becomes active, and a Where Halo appears paragraph says that at the notch Halo follows the pointer and checks the layers and positions of windows on screen (never names or contents), that it makes the same check at those changes, that it notices which app is in front when apps switch, and that it keeps none of this

### Requirement: Privacy Policy: clipboard copy while typing
Clipboard SHALL say that before each paste Halo copies the whole clipboard into memory, concealed items included, puts it back and drops it without writing, logging or sending it.

#### Scenario: Clipboard copy disclosed
- **WHEN** Clipboard and the retention list are read
- **THEN** Clipboard says the copy covers every format and items marked as concealed, is never written, logged or sent, and is not made or restored above 64 MB or under a clipboard privacy block; the concealed and transient skip applies only to the `{clipboard}` snippet and Teach Halo reads; and the retention list names what was on the clipboard before Halo typed

### Requirement: Privacy Policy: microphone choice in preferences
The Privacy Policy SHALL NOT say that Halo keeps no device identifier, because preferences keep the chosen microphone's name and ID, and Where it is kept SHALL say so.

#### Scenario: Microphone stored
- **WHEN** the Where it is kept paragraph is read
- **THEN** it says the chosen microphone is stored by the name and ID macOS gives it

### Requirement: Local device reads named
Both documents SHALL name every local read of a fact about the Mac that `develop` makes (the list is in the Privacy Policy requirement's "Every device fact listed" scenario) and say only the chosen microphone, the call app's name and speaker times kept with a meeting, a language model's measured speed and the service's last exit reason are saved, with a few derived codes in the logs on the Mac. The Terms SHALL say so under Your Mac and your data, next to the no-fingerprinting statement.

#### Scenario: Terms mention fingerprinting
- **WHEN** the Terms of Service are searched for "fingerprint"
- **THEN** Your Mac and your data says Halo does not fingerprint the Mac or the browser and names the hardware identifier, model, chip name, memory size, processor core and free disk space reads

### Requirement: Privacy Policy: model download request details
Model downloads SHALL say the standard request details name Halo and its build number and the versions of macOS's networking software and the Darwin system, which reveal the macOS version. Halo's Hub session SHALL send a fixed `Accept-Language: en`, so no request carries the user's preferred languages.

#### Scenario: No locale in a download
- **WHEN** `HubModelFileSource.uncachedConfiguration()` is inspected
- **THEN** its configuration's `Accept-Language` header is `en`

### Requirement: Privacy Policy: requests without GitHub
Contact SHALL let a person who cannot use GitHub send a question or request about their personal information in any other written form that reaches us, until the owner publishes an email address (OD-9).

#### Scenario: Fallback channel
- **WHEN** the Contact section is read
- **THEN** it gives the GitHub issues page and a written fallback for people who cannot use GitHub

### Requirement: Privacy Policy: rights, security and people you record
The Privacy Policy SHALL include a retention list, a people-you-record section, a security section, a rights section naming the GDPR, the UK GDPR and the California Consumer Privacy Act with a statement that there is no sale or sharing, a paragraph saying that a user who records or keeps information about others for work or a business decides how it is used and may have duties to those people, and a line on Global Privacy Control and Do Not Track.

#### Scenario: Rights
- **WHEN** the Your rights and choices section is read
- **THEN** it explains that the user holds their own data, names the laws above, says there is no sale or sharing, says who decides about information on others kept for work, and covers Global Privacy Control

### Requirement: Privacy Policy: library tied to this Mac
Backups SHALL say that the login keychain opens the library on this Mac, and that only the recovery key, with a copy of the library and its recovery file, opens that copy on another Mac.

#### Scenario: Backups to another Mac
- **WHEN** the Backups paragraph is read
- **THEN** it says the login keychain opens the library on this Mac, that the recovery key and a copy of the library with its recovery file can restore the copy on a compatible Mac, and to keep the recovery key apart from the Mac and its backups

### Requirement: Privacy Policy: contact data
The Privacy Policy SHALL have a When you contact us section that says GitHub issues are public, including notice, opt-out and license request issues, and gives the purpose, lawful basis and retention of what we receive privately, and that we are in the United States, so contact messages are handled there, in bold-led items (What we see, How we use it and why, How long we keep it, Who we disclose it to).

#### Scenario: Opt-out records
- **WHEN** the When you contact us section is read
- **THEN** it names the "Arbitration opt-out" issue, legitimate interest, keeping an opt-out record for as long as the Terms may apply, and "We are in the United States"

### Requirement: Privacy Policy: model downloads at launch
The Privacy Policy SHALL say that after the user first chooses to download models, Halo finishes any chosen model that is missing or failed its check each time it opens, unless Offline is on, and that a model removed in Settings stays out of that download until the user asks for it again.

#### Scenario: Automatically
- **WHEN** the Automatically subsection of What leaves your Mac is read
- **THEN** it describes the launch download of chosen models instead of saying nothing leaves automatically

### Requirement: Privacy Policy: owner retention defaults
The Privacy Policy SHALL state the dictation audio default of 7 days, the dictation text default of 30 days and the meeting audio defaults (the call 7 days, the owner's own side 30 days) as this build's behavior, and under Planned for later releases SHALL state the owner's later defaults: background recording text 90 days, and location and reminders never stored.

#### Scenario: Audio default
- **WHEN** the Keeping and deleting data section is read
- **THEN** it says "**Keep dictation audio** is 7 days" and lists Dictation audio as 7 days unless the user chooses otherwise

#### Scenario: Later defaults
- **WHEN** the Planned for later releases section is read
- **THEN** it gives the 90-day background text window and that location and reminders are never stored, and it does not describe personalization, meetings, notes or Ask as planned

#### Scenario: Meeting audio defaults
- **WHEN** the Keeping and deleting data section is read
- **THEN** it says **Keep my meeting audio** is 30 days and **Keep call audio** is 7 days

### Requirement: Terms of Service: arbitration only for app users who agreed
The Disputes and arbitration section SHALL apply only to a user who agreed in Halo to a version of the Terms that includes it. It SHALL say that it does not apply to someone who uses only the website, whose disputes about the website go to the courts named in Governing law and courts. Binding website-only visitors to arbitration SHALL require a clickwrap on the website, which is a counsel decision.

#### Scenario: Website-only visitor
- **WHEN** the first paragraph after the bold line of Disputes and arbitration is read
- **THEN** it says the section applies only to someone who agreed in Halo, that it does not apply to someone who uses only the website, and links to `terms.md#governing-law-and-courts`

### Requirement: Terms of Service: notice completion and tolling
Informal resolution first SHALL say when a notice of dispute is complete in both cases: on the day the user sends the details in the private way we gave, if we replied within 10 days, and on the day the issue was opened, if we did not. The 60 days SHALL run from the day the notice is complete, and time limits SHALL be paused from the day the notice is sent or the issue is opened until 60 days after the notice is complete.

#### Scenario: Notice complete after our reply
- **WHEN** the Informal resolution first subsection is read
- **THEN** it says the notice is complete on the day the details are sent if we replied within 10 days, on the day the issue was opened otherwise, and that time limits are paused from the day the issue is opened

#### Scenario: Our notice to the user
- **WHEN** Informal resolution first is read
- **THEN** it says "you and we", that whoever has the claim sends the notice, that we send a notice through contact details the user gave us, and that with none our demand or complaint counts as our notice of dispute

### Requirement: Privacy Policy kept apart from the Terms
The Terms of Service SHALL NOT make the Privacy Policy part of the Terms. They SHALL point to it, say it is not a set of terms the user agrees to and that it changes under its own Changes to this policy section, and the Entire agreement bullet SHALL name only the Terms and the license.

#### Scenario: Not incorporated
- **WHEN** Agreement and scope and the Entire agreement bullet are read
- **THEN** neither says the Privacy Policy is part of the Terms, and Agreement and scope says it is not a set of terms the user agrees to

#### Scenario: Descriptions are not warranties
- **WHEN** the Entire agreement bullet is read
- **THEN** it says descriptions of Halo on this website, in the repository or elsewhere, including of features not in the user's version, describe plans and are not promises or warranties, and points to What Halo is

### Requirement: Privacy Policy: voiceprint security incidents
The planned voice recognition part SHALL say how we would respond to a flaw that could expose voiceprints (fix it, publish a notice on the website and in the repository, and tell the user in Halo how to protect or delete voiceprints, within the time the law allows for a breach notice), and the written-policy sentence SHALL name the security-incident response. The Terms' list of biometric laws SHALL name Colorado Revised Statutes section 6-1-1314.

#### Scenario: Incident protocol
- **WHEN** the voice recognition part of the Privacy Policy and the Terms' list of biometric laws are read
- **THEN** the Privacy Policy has the If a flaw could expose voiceprints bullet and names the security incident in the written-policy sentence, and the Terms name Colorado's law

### Requirement: Privacy Policy: no absolute promise against crash loss
The Privacy Policy SHALL NOT promise that a crash cannot lose a dictation. Where it says Halo writes a dictation into the library while the user speaks, it SHALL say that Halo can recover it after a crash except about the last second of audio, or about the last ten seconds on power loss.

#### Scenario: No "cannot lose"
- **WHEN** both copies of the Privacy Policy are searched for "cannot lose"
- **THEN** there is no match, and the Don't keep sentence names the last second and the last ten seconds

### Requirement: Privacy Policy: website processor role and transfers
This website section SHALL say that AWS processes request data for us as our service provider under its data processing terms and may also use it only for security, abuse prevention and billing as its Privacy Notice describes, SHALL name the safeguard AWS relies on for transfers from the EU or UK. It SHALL NOT say that AWS uses visitor data "for any purposes of its own".

#### Scenario: Service provider and safeguards
- **WHEN** This website is read
- **THEN** it says "as our service provider", names the Standard Contractual Clauses and the EU-U.S. Data Privacy Framework, and does not contain "for any purposes of its own"

### Requirement: Terms of Service: background recording
What Halo is SHALL list background recording and a memory of what you tell Halo to remember among the features not in this build. Neither document SHALL say that this build has an Always-on pane, because it has none. Recording and consent SHALL have an "If you use features that record in the background" paragraph that puts the duty to record only where everyone it can hear may lawfully be recorded on the user, and forbids secret recording.

#### Scenario: Always-on covered
- **WHEN** What Halo is and Recording and consent are read
- **THEN** both name background recording, and Recording and consent says to pause or turn it off near people who have not agreed and never to record people secretly

### Requirement: In-app section links reach their heading
Every `privacy.md#x` and `terms.md#x` link in the bundled documents SHALL name a heading of that document by its GitHub-style anchor, and Halo's legal windows SHALL bring that document forward and scroll to the heading.

#### Scenario: Link from the arbitration notice
- **WHEN** the reader chooses Disputes and arbitration in the opening notice of the Terms inside Halo
- **THEN** the Terms window scrolls to the Disputes and arbitration heading, and `LegalDocumentTests` finds a heading for every section link in both bundled documents

### Requirement: Settings names the components the Terms point to
Settings › About SHALL credit every third-party component that Halo.app and its services link, with the license LICENSING.md gives it, because the Terms say About names them; mlx-swift SHALL be shown under the MIT license. Settings SHALL have no Always-on pane while this build does not record in the background.

#### Scenario: About matches the documents
- **WHEN** Settings › About is opened
- **THEN** About lists GRDB, SQLCipher (BSD 3-Clause), swift-crypto, EventSource and Swift Numerics, and shows mlx-swift as MIT, and Settings lists no Always-on pane

### Requirement: Privacy Policy: personalization in this build
The Privacy Policy SHALL describe the personalization that `develop` ships as current: the dictionary, snippets, learned spellings and suggestions, the replacements recorded with each dictation and the corrected text, the change record kept for Undo, the Learning switches, word boosting, Teach Halo and the Add to Halo Dictionary Service, and the clipboard reads for snippets and Teach Halo.

#### Scenario: Personalization not planned
- **WHEN** the Privacy Policy is searched for "Personal dictionary and context" and "does not keep a dictionary"
- **THEN** neither is found, and What Halo stores, How Halo processes your data and Keeping and deleting data each describe the dictionary and snippets

### Requirement: Privacy Policy: context read limits
Context read SHALL state the reads Use names on screen and Learn from my corrections make (the window title, about 2,000 characters around the cursor, the conversation names in Mail, Messages, Slack and Teams, and up to 4,000 characters around the cursor in a field Halo typed into within 10 minutes), that both are on by default, and that the read at the start of a dictation never reads a password field, a terminal or a browser's address or search bar.

#### Scenario: Window title read
- **WHEN** the Context read paragraphs are read
- **THEN** they name the window title, 2,000 and 4,000 characters, and say nothing else read is kept unless it ends up in dictated text or Halo learns a spelling from it, apart from the passage below

### Requirement: Privacy Policy: insertion check and learning passage
Context read SHALL say that the check after typing reads the whole field text before and briefly after insertion in any app Halo types into, terminals and address bars included, and keeps, logs and sends none of it, and that with Learn from my corrections on Halo keeps the typed words and up to 40 characters on each side in memory and uses them only within 10 minutes.

#### Scenario: Read-back and passage disclosed
- **WHEN** Context read and the retention list are read
- **THEN** they describe the check after typing in any app, terminals included, and the 40-character passage held in memory and used only within 10 minutes

#### Scenario: No ten-minute drop claimed
- **WHEN** the Summary, Learning from your fixes, What Halo never collects and the retention list are read
- **THEN** none says the passage is dropped after 10 minutes, and the retention list says it is held until the user switches apps, locks the screen, turns learning off, the Mac sleeps or Halo quits

### Requirement: Privacy Policy: no learned-word cascade promised
The Privacy Policy SHALL NOT promise that deleting a dictation deletes the spellings learned from it until the code does so. Deleting dictations SHALL say that deleting a dictation deletes its replacements and corrected text but not learned spellings.

#### Scenario: Deleting a dictation
- **WHEN** the Deleting dictations paragraph is read
- **THEN** it says learned spellings stay and names Clear Learned Words

### Requirement: Privacy Policy: dictionary deletion and the Undo record
Keeping and deleting data SHALL say that removing a dictionary word or snippet can be undone, so the record of the change, including removed words, stays in the encrypted library and this build has no control that removes it, and that removing the library folder is the only way to remove that record. People you record SHALL say the dictionary can hold other people's names.

#### Scenario: Undo record disclosed
- **WHEN** the retention list and the Dictionary and snippets paragraph are read
- **THEN** both say this build has no control that removes the record kept for Undo

### Requirement: Privacy Policy: word boosting model download
The Privacy Policy SHALL say the word boosting model (Parakeet CTC 110M, about 103 MB) is downloaded only when the user chooses it in Settings, Dictionary or Settings, Models, never by setup, and that Halo resumes it at launch only when it was checked in Settings, Models. The Terms SHALL list it with its CC BY 4.0 license.

#### Scenario: Model named in both
- **WHEN** both documents are searched for "Parakeet CTC 110M"
- **THEN** each finds it, and the Terms no longer say models for custom vocabulary are not in this build

### Requirement: Terms of Service: notices without a published address
Until an email or postal address for notices is published, a user who cannot open a GitHub issue SHALL be able to start an arbitration or a small claims case without a prior notice, the demand or claim counting as the notice, and SHALL be able to opt out in writing in the first notice, demand or court filing. Both opt-out paths SHALL use the sending date.

#### Scenario: No GitHub account
- **WHEN** Informal resolution first and Opting out are read
- **THEN** both give a path that needs no GitHub account and no published address, and Opting out says a written notice counts if sent within the 30 days

#### Scenario: Late opt-out only without GitHub
- **WHEN** Opting out is read
- **THEN** the opt-out stated in the first notice of dispute, demand or court filing is available only to a user who cannot open an issue on GitHub, and only while no email or postal address for notices was published by the end of the 30 days

### Requirement: Privacy Policy: disclosures of contact data
When you contact us SHALL say we do not sell contact information or share it for advertising, and SHALL list the only disclosures: service providers that carry our messages, legal requirements, protecting rights or safety in a legal dispute, and an organization that takes over Halo, which must follow the policy.

#### Scenario: Disclosure list
- **WHEN** the When you contact us section is read
- **THEN** it names those four disclosures and no other

## MODIFIED Requirements

### Requirement: Publisher, contact and no placeholders
Both documents SHALL name the publisher as CSK Venture Holdings, Inc. (the contracting party in the Terms and the party responsible for website and contact data in the Privacy Policy), SHALL give the repository's issues page as the contact with a note that issues are public, SHALL contain no personal name, email address or postal address, and SHALL contain no bracketed placeholder, TODO or draft marker. Both SHALL define "this build" and "this website" near the top and say that Halo is not yet generally available. Both SHALL name the model "S1-mini" with that exact casing wherever it is named.

#### Scenario: No placeholders
- **WHEN** both Markdown files are searched for `[`-delimited placeholders without a link target, "TODO", "TBD", "lorem" and `@`
- **THEN** there is no match

#### Scenario: Named publisher
- **WHEN** both Markdown files are searched for "the Halo project" and "CSK Venture Holdings, Inc."
- **THEN** the first finds nothing and the second is found in both
