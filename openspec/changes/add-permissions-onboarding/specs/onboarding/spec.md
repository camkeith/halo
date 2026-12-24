# Spec Delta: onboarding

## Purpose

Defines Halo's first-run onboarding: the window, the steps chosen for the running macOS permission regime, how each permission is requested, detected live and recovered, the background model download, the local transcription test, completion and resumption.

## ADDED Requirements

### Requirement: Onboarding replaces the main window until complete
Until onboarding is complete, Halo SHALL show the onboarding window instead of the main window at launch, on a Dock click and from the status item. Halo SHALL NOT show onboarding when it runs as a test host or in snapshot mode.

#### Scenario: First launch
- **WHEN** the app launches with no `onboarding.completed` value in its defaults and is not a test host
- **THEN** the onboarding window titled "Set Up Halo" opens on the Welcome step and the main window does not open

#### Scenario: Completed onboarding
- **WHEN** the app launches with `onboarding.completed` true
- **THEN** the main window opens and the onboarding window does not

#### Scenario: Test host
- **WHEN** the app runs as the `HaloAppTests` host
- **THEN** no onboarding window opens and no download starts

### Requirement: Onboarding window layout
The onboarding window SHALL be titlebar-only, not resizable, 760 by 520 points of content (`HaloTokens.Onboarding`), and paint `ground` under the safe areas. Its plate, in the leading `HaloTokens.Onboarding.plateWidth` (280 points), SHALL be drawn Lydite with grain in both appearances, inset 12 points with the xl radius, and hold the glossy mark, the step index and the model ledger. Its trailing column SHALL own one scroll view that paints `ground` under the safe areas.

#### Scenario: Window geometry
- **WHEN** the onboarding window is created
- **THEN** its content size is 760 by 520, its style mask has no `.resizable`, it has `.fullSizeContentView`, and its titlebar is transparent

### Requirement: Window buttons clear of the plate
The plate SHALL start 12 points below the 28-point titlebar band, so the close and minimize buttons sit on the ground clear of its corner, and the window SHALL hide its zoom button, since it cannot be resized.

#### Scenario: Titlebar band
- **WHEN** the onboarding window is created
- **THEN** its zoom button is hidden and the plate's top edge is 40 points below the window's top edge

#### Scenario: No band under the titlebar
- **WHEN** the window is captured in either appearance
- **THEN** the column's pixels 4 points below the top edge match the `ground` token

### Requirement: Actions stay visible and nothing scrolls
The actions row SHALL be pinned below the column's scrolling content, painting `ground`, and no step SHALL need scrolling at the default text size.

#### Scenario: Nothing scrolls
- **WHEN** any registered onboarding fixture window is laid out
- **THEN** the column scroll view's document height is at most its clip height and the primary action is visible

### Requirement: Permission regime and pane names
Halo SHALL pick the permission regime from the running macOS version: 26.x Accessibility, 27.0 to 27.2 Device Control and Data Access, 27.3 and later System & App Protection Override. It SHALL name the typing permission's list exactly as that regime names it in every headline, paragraph, guide line and accessibility label.

#### Scenario: macOS 27.2
- **WHEN** the regime is Device Control and Data Access
- **THEN** the typing step's headline, paragraph, step name and guide lines name "Device Control and Data Access" and never "Accessibility"

#### Scenario: Later major version
- **WHEN** the running macOS is 28.0
- **THEN** the regime is System & App Protection Override

### Requirement: Step order before macOS 27.3
On 26.x and 27.0 to 27.2 the numbered steps SHALL be Microphone, typing and Try it, with an Input Monitoring step before Try it only when typing is skipped or not granted.

#### Scenario: Typing granted
- **WHEN** the regime is Accessibility and the control scope is full
- **THEN** the plate lists "1 Microphone", "2 Accessibility", "3 Try it" and no Input Monitoring step

#### Scenario: Typing skipped
- **WHEN** the regime is Accessibility and the user chose Not Now on the typing step
- **THEN** an Input Monitoring step appears as step 3 and Try it becomes step 4

### Requirement: Step order on macOS 27.3 and later
On 27.3 and later the numbered steps SHALL be Microphone, Input Monitoring, System & App Protection Override and Try it, in that order.

#### Scenario: macOS 27.3
- **WHEN** the regime is System & App Protection Override
- **THEN** the plate lists Microphone, Input Monitoring, System & App Protection Override and Try it as steps 1 to 4

### Requirement: Each permission step explains, deep-links and can be skipped
Every permission step SHALL show one line saying what Halo does and does not do with the permission, a primary action that requests it or opens its exact System Settings pane, the written path to that pane (ending with "If Settings shows another page, close any open sheet."), and Not Now. When a deep link cannot be opened, Halo SHALL open the Privacy & Security root.

#### Scenario: Open the pane
- **WHEN** the user presses the primary action on the Input Monitoring step
- **THEN** Halo calls `CGRequestListenEventAccess()`, opens `x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent`, and shows the Settings guide with "Privacy & Security › Input Monitoring"

### Requirement: Skipped steps
A skipped step SHALL be remembered. A skipped typing or Input Monitoring step SHALL NOT raise attention later; a skipped Microphone SHALL still raise attention after onboarding. The plate SHALL mark a skipped step with a dash in ink-3, never the done checkmark or a pending numeral, and the step index's accessibility label SHALL name it as skipped.

#### Scenario: Skip typing
- **WHEN** the user presses Not Now on the typing step
- **THEN** `onboarding.skipped` contains `typing`, the flow advances, and the Complete screen shows typing as "Clipboard only"

#### Scenario: Skipped steps on Complete
- **WHEN** onboarding reaches Complete on macOS 26.1 with Accessibility skipped
- **THEN** the plate lists the Input Monitoring step that skipping typing adds, shows a dash beside Accessibility, and the step index reads "3 of 4 steps done, Accessibility skipped"

### Requirement: Trust copy stays inside the product
Onboarding copy SHALL NOT promise more than the product does: it SHALL say "nothing leaves without asking" rather than "nothing leaves", and the Microphone line SHALL describe every time Halo listens (holding its key, the test, a meeting recording).

#### Scenario: Welcome
- **WHEN** the Welcome step is shown
- **THEN** its paragraph says there is no account and that nothing leaves without asking, and no onboarding text says "nothing you say leaves"

### Requirement: Typing request on macOS 27.3
On macOS 27.3 and later, every direct-edition typing action SHALL request only the application selected in the native picker. It SHALL pass that bundle identifier with the AX target and prompt options. It SHALL NOT request all applications, targetless trust or event posting.

#### Scenario: Select an application
- **WHEN** a user selects TextEdit for typing
- **THEN** Halo asks macOS only for TextEdit and leaves the native prompt visible

#### Scenario: Cancel or skip
- **WHEN** the user cancels the picker or skips typing setup
- **THEN** Halo makes no system permission request and opens no Settings pane. Dictation can copy text for the user to paste.

#### Scenario: Manage a prior request
- **WHEN** the user selects Open System Settings after a targeted request
- **THEN** Halo opens the typing pane with a guide for Choose Apps and manual paste

#### Scenario: Sandboxed edition on 27.3
- **WHEN** the sandboxed edition lacks an existing event-posting grant
- **THEN** Halo offers manual paste and makes no permission request for typing or event posting

### Requirement: Grants are detected live
While a permission step, the Settings guide or Diagnostics is visible, Halo SHALL re-check that permission every 500 ms and at once when Halo becomes active, without a relaunch. On a grant Halo SHALL show the granted state within 0.5 seconds, request activation if another app is frontmost, show "Allowed" with Back to Halo in the guide, and advance 0.6 seconds later (at most 1.2 seconds after the grant), except on the Microphone step.

#### Scenario: Accessibility granted in System Settings
- **WHEN** the typing step is visible and the user turns Halo on in System Settings
- **THEN** within 0.5 seconds the step shows "Halo can type into every app." and the guide shows "Allowed" with Back to Halo, Halo requests activation, and the next step appears at most 1.2 seconds after the grant

#### Scenario: Back to Halo
- **WHEN** the guide shows "Allowed" and the user presses Back to Halo
- **THEN** Halo becomes the active app and the guide closes

### Requirement: Settings guide placement and dismissal
The Settings guide SHALL be a non-activating floating panel at the top right of the screen holding the onboarding window, SHALL never become a drag tile, and SHALL close on Close, when Halo becomes active, when System Settings quits, or when an app other than Halo and System Settings becomes frontmost.

#### Scenario: User leaves for another app
- **WHEN** the guide is visible and the user switches from System Settings to another app
- **THEN** the guide closes

### Requirement: Quit and Reopen for cached checks
When Halo becomes active after opening a pane and a typing or Input Monitoring check still reads off 3 seconds later, the step SHALL offer Quit and Reopen, which relaunches Halo at the same step. The Microphone step SHALL NOT offer it. Halo SHALL NOT run `tccutil`.

#### Scenario: Stale listen check
- **WHEN** Halo opened the Input Monitoring pane, Halo becomes active again, and the listen check still reads off 3 seconds later
- **THEN** the step shows "Already turned it on? macOS applies it after Halo reopens." and a Quit and Reopen button

#### Scenario: Relaunch resumes
- **WHEN** the user presses Quit and Reopen on the Input Monitoring step
- **THEN** a new Halo process opens the onboarding window on the Input Monitoring step and the old process exits

### Requirement: Choose Apps scope is explained
On 27.3 and later, the typing step SHALL treat `chosenAppsOnly` as a successful grant. It SHALL explain that Halo types in the chosen apps and copies elsewhere. After a grant it SHALL explain the blue system indicator. A pre-existing all-applications grant SHALL continue to be reported as such.

#### Scenario: Chosen apps only
- **WHEN** the process is trusted and the read-only all-applications check is false
- **THEN** the step offers Continue and reports "Halo can type into the apps you chose."

### Requirement: Typing step on macOS 27.3 before the grant
The direct edition SHALL explain app selection, the system permission name, the cursor text it can use and the option to skip setup and paste manually.

#### Scenario: Before the grant on 27.3
- **WHEN** the typing step is visible without a grant
- **THEN** Choose an App opens the native picker and Not Now continues setup with manual paste

### Requirement: Microphone request and denial
The Microphone step SHALL request access with `AVCaptureDevice.requestAccess(for: .audio)` and show "Waiting for macOS" until macOS answers. A denied or restricted Microphone SHALL show "Halo can't hear you yet." with Open System Settings to the `Privacy_Microphone` pane.

#### Scenario: Denied
- **WHEN** the system alert is answered with Don't Allow
- **THEN** the step shows "Halo can't hear you yet." and Open System Settings

### Requirement: Microphone meter proves the microphone works
After the Microphone is granted, the step SHALL show a live input level meter from `AVAudioEngine` with the input device's name, "Heard you" once the level stays above -40 dBFS for 300 ms (then advance 0.6 seconds later, with Continue always available), and "No sound from <device>. Check that it isn't muted." with Open Sound Settings when no level above -60 dBFS arrives within 5 seconds. The audio engine SHALL run only while this step (after grant) or Try it is visible.

#### Scenario: Grant then speak
- **WHEN** the user allows the microphone and speaks
- **THEN** the meter's lit ticks are gold while it captures and "Heard you" appears

#### Scenario: A pending microphone proof becomes invalid
- **WHEN** Halo detects an input rebuild or loss, or the effective input or microphone grant changes after "Heard you" and before the automatic advance
- **THEN** Halo clears the proof and cancels its pending advance
- **AND** further automatic advancement requires fresh microphone proof

#### Scenario: The shared input has not switched yet
- **WHEN** onboarding selects an input while dictation still owns a different running input, or that input restarts before the pending advance
- **THEN** the old input's samples cannot complete the check, and automatic advancement waits for fresh proof from the selected running input

#### Scenario: No sound
- **WHEN** no level above -60 dBFS arrives within 5 seconds of the grant
- **THEN** the headline reads "Halo can't hear anything yet." above the no-sound line, with Open Sound Settings and Continue

#### Scenario: Leaving the step stops the microphone
- **WHEN** the user presses Continue on the Microphone step
- **THEN** the audio engine is stopped before the next step appears

### Requirement: The microphone stops when the window is not visible
Minimizing the onboarding window, hiding Halo, closing the window or turning the Microphone off in System Settings SHALL stop the audio engine, and showing an open window again SHALL restart it on the Microphone (granted) or Try it step.

#### Scenario: Minimizing stops the microphone
- **WHEN** the user minimizes the onboarding window, or hides Halo, on the Microphone (granted) or Try it step
- **THEN** the audio engine stops, and it starts again when the window shows again

### Requirement: Microphone device states
When the default input is a Bluetooth device the Microphone step SHALL say that Bluetooth mics switch to call quality. When no input device exists it SHALL show "Connect a microphone." without installing a tap, and SHALL pick up a device connected later, or a changed default input, without leaving the step.

#### Scenario: No microphone
- **WHEN** the Mac has no default input device or the input format has 0 channels or a 0 Hz sample rate
- **THEN** the step shows "Connect a microphone." with Open Sound Settings, no tap is installed, and the app does not crash

#### Scenario: Default input changes
- **WHEN** AirPods connect while the meter runs
- **THEN** the tap is reinstalled for the new device, the device name updates, and the Bluetooth line appears

#### Scenario: Capture fails on a present device
- **WHEN** the capture stops or fails to start while the same default input stays connected (a Bluetooth renegotiation, an engine start error)
- **THEN** Halo retries the capture on each 500 ms check without leaving the step, and an engine start error reads as the no-sound state, not "Connect a microphone."

### Requirement: Download consent on Welcome
The Welcome step SHALL state before its primary action that Get Started downloads the checked models, with their size, from Hugging Face, and SHALL show neither that line nor Download Later when none is left to download. Get Started SHALL store the identifiers of the models requested and install them one at a time, in checklist order, while the user continues. Download Later SHALL store no consent, and the ledger SHALL then offer Download Models. Onboarding SHALL make no other network request.

#### Scenario: Default checklist size
- **WHEN** Welcome shows with the default checklist and nothing installed
- **THEN** the line reads that Get Started downloads the checked models (1.1 GB, once) from Hugging Face

#### Scenario: Nothing left to download
- **WHEN** every checked model is already on this Mac
- **THEN** Welcome shows no download line and no Download Later, and Get Started continues setup

#### Scenario: Get Started
- **WHEN** the user presses Get Started
- **THEN** `onboarding.downloadConsent` is true, Parakeet Ultra starts installing, and S1-mini starts only after Ultra's install ends

#### Scenario: Download Later
- **WHEN** the user presses Download Later
- **THEN** no install starts, `onboarding.downloadConsent` is not set, and the ledger shows one "Download Models (1.1 GB)" control that installs both models in order

### Requirement: Downloads continue and resume
The onboarding model installs SHALL keep running after Open Halo. A launch SHALL resume only models still selected from the accepted checklist that need downloading. Removing a model or interrupting downloads with Offline SHALL prevent automatic resumption. For older preferences that store consent and a selection, Halo SHALL preserve that selection as the limit of the original consent.

#### Scenario: Checking another model after Get Started
- **WHEN** the person requested only the cleanup model, then checks the speech model and relaunches without pressing Download
- **THEN** Halo does not queue speech, and both speech exercises offer a download or Skip

#### Scenario: Quit during the download
- **WHEN** Halo quits while S1-mini is downloading and is launched again before onboarding is complete
- **THEN** the S1-mini install resumes without the user pressing Get Started again

#### Scenario: Open Halo during the download
- **WHEN** the user presses Open Halo while S1-mini is downloading, then quits Halo and launches it again
- **THEN** the main window opens and the S1-mini install resumes from the bytes kept in staging

### Requirement: One ledger download control
After Download Later the ledger SHALL show one Download Models control, with the total size of the models not downloaded, that installs them in order. On Welcome the ledger SHALL show no download control, since Get Started is the consent.

#### Scenario: Welcome
- **WHEN** the Welcome step shows and no model is downloaded
- **THEN** the ledger lists each model's size and shows no download control

### Requirement: Model ledger
The plate's ledger SHALL show, in Martian Mono, each onboarding model's completed and total bytes, rate and time left while downloading, "verifying SHA-256" while verifying, "loading" for Parakeet Ultra until the speech service reports its engine ready, and a provenance hallmark when ready. A model without an engine in this change (S1-mini) SHALL go from verifying to its hallmark.

#### Scenario: Download progress
- **WHEN** Parakeet Ultra is downloading
- **THEN** the ledger shows "<completed> / 632.2 MB", a rate in MB/s and a time left

#### Scenario: Verified
- **WHEN** Parakeet Ultra's readiness becomes ready
- **THEN** the ledger shows "loading" until `prepare()` reports Ultra ready, then the hallmark "on this Mac · SHA-256 315ba01f"

### Requirement: Ledger failures
A download, space or integrity failure, and Parakeet Ultra's engine failing or not becoming ready within 180 seconds, SHALL show one sentence for its cause and Try Again.

#### Scenario: Not enough space
- **WHEN** the install fails with `insufficientSpace`
- **THEN** the ledger row says how much space is needed and free, and Try Again starts the install again

#### Scenario: Engine does not start
- **WHEN** Ultra reports `.failed` or is not ready 180 seconds after its install
- **THEN** the row says "Parakeet Ultra couldn't start." and Try Again starts the load and its polling again

#### Scenario: A failed engine load is not restarted
- **WHEN** Ultra's load fails while onboarding follows it
- **THEN** the row shows the failure at the next poll, within about a second, and no new load starts until Try Again

### Requirement: Try it without an input device
With the Microphone allowed but no usable input device, Try it SHALL show "Connect a microphone." with Open Sound Settings and Skip in place of the Hold to Talk control, and SHALL pick up a device connected later.

#### Scenario: No input device
- **WHEN** the Microphone is allowed and no input device is connected on the Try it step
- **THEN** Try it shows "Connect a microphone." with Open Sound Settings and Skip, and the Hold to Talk control is not shown

### Requirement: Try it input
The Try it step SHALL record while the user holds Fn, or Control and Option, or presses and holds the Hold to Talk control (with the mouse, or Space while it has focus), while the onboarding window is key, needing no permission other than the Microphone. Key holds shorter than 300 ms SHALL NOT be sent, and recordings SHALL stop at 15 seconds.

#### Scenario: Too short
- **WHEN** the user taps Fn for 150 ms
- **THEN** nothing is sent to the service and the step says "Hold the key while you speak."

#### Scenario: Space on the control
- **WHEN** the Hold to Talk control has keyboard focus and the user holds Space for 2 seconds
- **THEN** Halo records for those 2 seconds and key repeats do not restart the recording

### Requirement: Try it hands-free and cancel
A click on the Hold to Talk control, Return, or the control's accessibility action SHALL start a hands-free recording that the next click, Return or accessibility action stops. While a hands-free recording runs the control SHALL read "Stop", and while any recording runs its accessibility value SHALL be "Recording". Esc while recording SHALL cancel without sending.

#### Scenario: VoiceOver hands-free
- **WHEN** VoiceOver activates the Hold to Talk control, the user speaks, and VoiceOver activates it again
- **THEN** Halo records between the two activations, the control reads "Stop" with the value "Recording" in between, Halo transcribes, and announces the transcript

#### Scenario: Esc cancels
- **WHEN** the user presses Esc while Try it is recording
- **THEN** nothing is sent to the service and the step returns to ready

### Requirement: Try it transcribes locally and shows the measured latency
On start Halo SHALL prewarm the engine and stream 16 kHz mono audio to the speech service; on stop it SHALL finish the session and show the words in New York in a practice field, followed by a hallmark with the engine's name and the time from stop to the transcript in seconds with two decimals. The transcript and audio SHALL NOT be stored or logged.

#### Scenario: Hold Fn and say hello
- **WHEN** Parakeet Ultra is ready and the user holds Fn, says "hello", and releases
- **THEN** the practice field shows the words and the hallmark reads "on this Mac · Parakeet Ultra · <n.nn> s"

#### Scenario: Fallback engine
- **WHEN** Ultra is still loading and the service routes English to Apple Speech
- **THEN** the hallmark names Apple Speech and a caption says Parakeet Ultra is still loading

#### Scenario: Silence
- **WHEN** the transcript text is empty
- **THEN** the step says "Halo didn't catch any words. Hold a little longer and speak up." and offers Try Again

### Requirement: Try it is never a dead step
The Hold to Talk control SHALL be enabled only when the Microphone is granted, the capture is running on an input device, and `SpeechServiceStatus.canServe` is true for the chosen language. Without the Microphone, Try it SHALL show "Halo can't hear you yet." with Allow Microphone and Skip. Without an engine, Try it SHALL say why from the ledger state (not downloaded, downloading, loading, download failed, engine failed) and offer the matching action.

#### Scenario: Microphone skipped
- **WHEN** the user chose Not Now on the Microphone step and reaches Try it
- **THEN** Try it shows "Halo can't hear you yet." with Allow Microphone and Skip, and the Hold to Talk control is not shown

#### Scenario: Model downloading
- **WHEN** no engine can serve the chosen language and Parakeet Ultra is downloading
- **THEN** the control is disabled and the step says "Waiting for the speech model to finish downloading."

#### Scenario: Download failed
- **WHEN** no engine can serve the chosen language and the Parakeet Ultra install failed
- **THEN** the step says "The speech model didn't download. Try Again starts the download again." and its primary action is Try Again, which installs Parakeet Ultra again

#### Scenario: Not downloaded
- **WHEN** the user pressed Download Later and reaches Try it
- **THEN** the step says "The speech model isn't downloaded yet. Download Models gets it from Hugging Face.", its primary action is "Download Models (1.1 GB)", which stores consent and installs the models in order, and the ledger shows no second download control

### Requirement: Test language
Try it SHALL offer English, German, French, Spanish, Portuguese, Italian and Dutch, and SHALL default to the system language when it is one of them and to English otherwise. The choice SHALL apply to the test only and SHALL NOT be stored.

#### Scenario: German system
- **WHEN** the system language is German
- **THEN** the picker shows German and the session request names `de`

### Requirement: Globe key advice
When the Globe key's action (`AppleFnUsageType` in `com.apple.HIToolbox`) is not Do Nothing, Try it SHALL lead with "Hold Control and Option and say hello.", show one line naming the action (or "may open Emoji or switch input sources" when unset) with Open Keyboard Settings, and SHALL switch the headline back to "Hold Fn and say hello." and hide the line live when the value becomes 0.

#### Scenario: Unset Globe key
- **WHEN** `AppleFnUsageType` does not exist
- **THEN** Try it's headline is "Hold Control and Option and say hello." and it shows the Globe line with Open Keyboard Settings

#### Scenario: Set to Do Nothing
- **WHEN** the value becomes 0 while Try it is visible
- **THEN** the headline becomes "Hold Fn and say hello." and the Globe line disappears

### Requirement: Completion
The Complete step SHALL list the Microphone, typing and Fn key states, each onboarding model's state and the fastest Try it latency when one ran. Its primary action SHALL set `onboarding.completed`, close the onboarding window and open the main window.

#### Scenario: Finish
- **WHEN** the user presses Open Halo on the Complete step
- **THEN** `onboarding.completed` is true, the main window opens, and later launches never show onboarding

### Requirement: Resumption
Until onboarding is complete, Halo SHALL store the current step in `onboarding.step` and reopen at it. Closing the window SHALL keep Halo running, and the status item SHALL offer Finish Setting Up Halo.

#### Scenario: Close mid-way
- **WHEN** the user closes the onboarding window on the typing step and clicks Halo in the Dock
- **THEN** the onboarding window reopens on the typing step

### Requirement: Keyboard and VoiceOver
Every onboarding control SHALL be reachable from the keyboard, with Return as the primary action and no shortcut on Not Now. Headlines SHALL be accessibility headings, permission states SHALL be accessibility values, and state changes, "Listening", transcripts and finished downloads SHALL be announced. Each step's accessibility strings SHALL come from its view state.

#### Scenario: VoiceOver on a permission step
- **WHEN** VoiceOver focuses the typing step
- **THEN** it reads the headline as a heading and the permission state as the value of its row

#### Scenario: Esc does not skip
- **WHEN** the user presses Esc on a permission step
- **THEN** the step does not change

### Requirement: Motion and color
The mark SHALL turn 180 degrees in 280 ms on the window's first appearance in a process. With Reduce Motion on, every transform SHALL become a 120 ms opacity change and the turn SHALL NOT run. Gold SHALL appear only on the mark, while capturing, and on hallmarks. Light and dark appearances SHALL both be supported.

#### Scenario: Reduce Motion
- **WHEN** Reduce Motion is on and the window opens
- **THEN** the mark does not rotate and steps change with an opacity fade only

### Requirement: Onboarding screens are in the snapshot registry
Every onboarding step and state named in design.md D15, the Settings guide panel and the Diagnostics window SHALL be registered in the Debug snapshot registry with fixed fixture inputs built through the same state builder the app uses and no live probes, audio, timers or services, so `make snapshots` writes a light and a dark PNG of each whole window.

#### Scenario: Snapshot run
- **WHEN** `make snapshots` runs
- **THEN** `build/snapshots` holds 90 PNGs; the onboarding PNGs, including `onboarding-try-result-light.png` and `onboarding-try-result-dark.png`, are 1520 by 1040 pixels and the Diagnostics PNGs are 1280 by 1120 pixels on a 2x display


### Requirement: Speech exercise readiness
Try it and Any app SHALL show the required speech engine's state before inviting dictation. A blocked exercise SHALL offer Skip. The exercise download SHALL request only speech, independently of the optional model checklist.

#### Scenario: Speech is missing
- **WHEN** only cleanup is selected and no installed engine can serve the language
- **THEN** the exercise offers Download Speech Model and Skip, and the checklist keeps its own download action

#### Scenario: Speech is pending
- **WHEN** the speech model is queued, downloading, paused, verifying or starting
- **THEN** the exercise describes the current state and does not invite recording

#### Scenario: Speech is usable
- **WHEN** the routed speech engine can serve the exercise language and its required check passes
- **THEN** the exercise displays its recording instructions without waiting on optional cleanup
