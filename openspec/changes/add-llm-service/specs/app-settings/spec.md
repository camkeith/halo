# Spec Delta: app-settings

## Purpose

Settings panes for what Halo can show today, the speech engine pin, in-app Privacy Policy and Terms, and the thick hourglass at 24 pt or larger.

## ADDED Requirements

### Requirement: Language model offer follows the first consumer
While no feature sends text to a language model, Settings SHALL NOT offer a language model download, the Best for this Mac block or Use as Main Model. One app constant SHALL gate all three, off in this change, and every gated view SHALL still be built, tested and rendered by `make snapshots`.

#### Scenario: Release build today
- **WHEN** Settings › Models opens in a Release build of this change on a 48 GB Mac with no language model installed
- **THEN** the This Mac line includes "Halo can use 38.1 GB for language models", and there is no Language models section, no Download button for a language model and no Best for this Mac block

#### Scenario: Installed model with the offer off
- **WHEN** a language model is installed and the offer is off
- **THEN** the Language models section lists it with Verify Now, Show in Finder and Remove..., and no Use as Main Model button

### Requirement: Language models section
Settings › Models SHALL show a Language models section when at least one language model is installed or downloading (or, with the offer on, when none is), listing every such language model.

#### Scenario: Nothing installed with the offer off
- **WHEN** no language model is installed or downloading and the offer is off
- **THEN** the pane has no Language models section

### Requirement: One row anatomy in the Models pane
Each language model row SHALL use the Speech and Cleanup rows' anatomy and button slots (name, status sentence, size, short revision, the verified hallmark once checked, inline Download, Resume or Re-download, Verify Now, Show in Finder, Remove...), plus fixed-column state words (role and residency, never a radio), the name in Martian Mono and its speed. It SHALL have no overflow menu and no details popover.

#### Scenario: Dev Mac with the tier default on disk
- **WHEN** Settings › Models opens on a 48 GB Mac with Qwen3.6-35B-A3B installed as the main model and nothing resident
- **THEN** its row reads "Main model · on disk" with "20.4 GB" and its verified hallmark

### Requirement: Status sentence order
Each language model row SHALL show one status sentence with the most limiting fact first: an integrity failure, a failed quick check, an unavailable assigned model, a queued switch, a restarted service, then the speed and fit.

#### Scenario: Assigned model unavailable
- **WHEN** the selected main model fails verification at launch or its files are missing
- **THEN** its row reads "Assigned model unavailable:" followed by the reason and "Halo uses <fallback> until you fix it.", with Verify Now and Re-download, and also Show in Finder and Remove... when its files are on disk

### Requirement: Speed words
Each language model row SHALL show its speed as seconds per answer followed by "here" when measured on this Mac or "est." otherwise, and SHALL never show tokens per second.

#### Scenario: Before a measurement
- **WHEN** a model is installed but its speed check has not finished
- **THEN** its row shows seconds per answer followed by "est."

#### Scenario: After a measurement
- **WHEN** its speed check finishes
- **THEN** its row shows seconds per answer followed by "here"

### Requirement: Honest caption and memory line
The Language models caption SHALL read "Language models run on this Mac. No feature in this version of Halo sends them text." and SHALL name no feature that does not exist. The This Mac line SHALL state how much memory Halo can use for language models in decimal GB with one decimal place, read by the app without launching the language model service.

#### Scenario: Budget on the dev Mac
- **WHEN** the working set is 40,201,000,000 bytes on a 48 GB Mac
- **THEN** the This Mac line includes "Halo can use 38.1 GB for language models"

### Requirement: Live memory sentence below 16 GiB
On Macs with less than 16 GiB the This Mac line SHALL show a live sentence from free memory instead of the budget, only while a language model is offered or listed (the offer is on, or one is installed or downloading).

#### Scenario: 8 GB Mac
- **WHEN** Settings › Models opens on an 8 GB Mac with 3 GB free, with the offer on or a language model installed
- **THEN** the section shows "Close other apps to free about 1.8 GB." and no static fit figure, and no Best for this Mac block

#### Scenario: 8 GB Mac with nothing offered
- **WHEN** Settings › Models opens on an 8 GB Mac with the offer off and no language model installed or downloading
- **THEN** the This Mac line has no language model sentence and there is no Language models section

### Requirement: Fit words
A ready row with nothing more limiting, and every catalog entry, SHALL say whether the model fits the language model budget at the notes context by the refitted formula: "Fits this Mac." or "Needs N GB of memory; Halo can use M GB." A model the catalog does not describe, or a Mac below 16 GiB, SHALL get no fit words.

#### Scenario: Installed model that fits
- **WHEN** the 35B-A3B, needing 21.8 GB at the notes context, is on disk on a 48 GB Mac with nothing more limiting to say
- **THEN** its row ends with "Fits this Mac."

### Requirement: Download progress on the row
A language model that is queued, downloading, paused, verifying, checking or measuring SHALL show its phase on its own row in the Speech rows' words, with Pause and Cancel while downloading and Resume while paused or failed, under the one cartouche "Downloads leave this Mac: huggingface.co and its download network." that the whole pane uses. A download SHALL be refused before it starts when the disk lacks room, and a failed download SHALL keep its verified bytes and state its reason.

#### Scenario: Progress words
- **WHEN** a 3.1 GB download has 1.3 GB verified and is running
- **THEN** its row reads "Downloading 1.3 GB of 3.1 GB" with Pause and Cancel

#### Scenario: Queued and paused words
- **WHEN** a second download waits behind the 4B and a third is paused at 1.3 of 3.1 GB
- **THEN** the rows read "Queued. Starts after Qwen3.5-4B-MLX-4bit." and "Paused. 1.3 GB of 3.1 GB kept." with Resume

#### Scenario: Download fails
- **WHEN** the network drops at 1.3 of 3.1 GB
- **THEN** the row reads "Couldn't reach Hugging Face. 1.3 GB of 3.1 GB kept." with Resume

#### Scenario: Not enough disk
- **WHEN** the owner starts a 20.4 GB download with 12.0 GB free
- **THEN** nothing is requested and the row reads "Needs 20.4 GB of disk; 12.0 GB free."

#### Scenario: Download finishes
- **WHEN** a downloaded model verifies, passes its quick check and finishes its speed check
- **THEN** its row shows its state words, size and a speed marked "here", and no progress words

### Requirement: Stage announcements and keyboard reach
The pane SHALL announce to VoiceOver when a language model download starts, pauses, installs or fails and when its quick check passes or fails, and SHALL NOT announce percentages. Each row SHALL expose its buttons as accessibility actions.

#### Scenario: Install announced
- **WHEN** a language model finishes installing while Settings is open
- **THEN** VoiceOver announces "<model> installed" once

### Requirement: Switching the main model
With the offer on, each row that has not failed its quick check and is not the main model SHALL have a Use as Main Model button that opens a popover with one cost sentence first, Cancel and Switch. Switch SHALL run the quick check first when it has not run on this engine, SHALL NOT activate a model that failed it, and SHALL then run the service's switch transaction. A time figure SHALL appear only when it has a measured basis on this Mac.

#### Scenario: Switch refused by a failed quick check
- **WHEN** the owner switches to a model whose quick check then fails
- **THEN** the service is never asked to activate it, the previous model stays the main model, and the row reads "Didn't pass Halo's quick check:" followed by the reason

#### Scenario: No load measured yet
- **WHEN** the popover opens on a Mac where no language model load has been measured
- **THEN** its cost line has no "about N s" clause

### Requirement: Main model selection
When the selected main model is not installed and ready, Halo SHALL select the tier default if it is installed and passed its quick check, else the best installed model that passed its quick check, else none, without a click. Removing the main model SHALL name the result in its confirmation.

#### Scenario: First install
- **WHEN** the first language model installs and passes its quick check while no main model is selected
- **THEN** its row reads "Main model · on disk"

### Requirement: Refused and queued switches
A refused switch SHALL keep the previous main model and state the reason on the row. A switch queued for memory SHALL read "Switches when memory frees up: needs N GB, N GB free" with Cancel.

#### Scenario: Not enough memory
- **WHEN** the service replies `queued` with 10.2 GB needed and 6.1 GB free
- **THEN** the target row reads "Switches when memory frees up: needs 10.2 GB, 6.1 GB free" with Cancel, and the current main model keeps its role words

### Requirement: Best for this Mac block
With the offer on, the pane SHALL show a Best for this Mac block for the Main model job from the bundled catalog: the Best entry and up to two more eligible entries that fit, each with evidence words (lab scores labelled "lab", speed "here" or "est.") and its install state or Download with its size, a count line with See All when more fit, and the lab run date with no update instruction.

#### Scenario: Best already in use
- **WHEN** the main model is the catalog's Best for this Mac
- **THEN** the block reads "Halo is using the best tested model for this Mac." with the alternatives below it

#### Scenario: Best installed but not the main model
- **WHEN** Best is on disk and another model is the main model
- **THEN** the block reads "<model> is the best main model for this Mac on Halo's tests." with Use as Main Model...

#### Scenario: Old lab results
- **WHEN** the lab run is more than 60 days old
- **THEN** the block reads "Lab results from" followed by the date, with no instruction to update

### Requirement: One pick for this Mac
One pick SHALL name Halo's recommendation in both the Best block and the no-model row. The Best block SHALL be absent while the no-model row shows, on Macs with less than 16 GiB, and when the catalog has no lab results.

#### Scenario: No duplicate recommendation
- **WHEN** no language model is installed on a 16 GB Mac and the catalog has lab results
- **THEN** only the no-model row names a model, and it names the ranking's Best

### Requirement: Catalog list sheet
See All SHALL open a sheet listing every catalog entry with the same row anatomy, entries that fit this Mac first in ranking order, and SHALL make no network request until Download is pressed. Only an entry that fits SHALL offer Download and a speed; an entry that does not fit SHALL say why instead.

#### Scenario: Opening the list
- **WHEN** the owner opens See All with no download running
- **THEN** the sheet lists every catalog entry and no network request is made

#### Scenario: Entry that does not fit
- **WHEN** See All opens on a 16 GB Mac where Halo can use 6.4 GB and the 35B-A3B needs 21.8 GB
- **THEN** its entry reads "Needs 21.8 GB of memory; Halo can use 6.4 GB." with no Download and no speed, below the entries that fit

### Requirement: No language model yet
With the offer on and no language model installed, the Language models section SHALL show one checkbox row for Halo's pick for this Mac (the ranking's Best when the catalog has lab results, else the tier default), checked, with "Recommended language model for this Mac." (not the speech rows' "Recommended for this Mac.", so the pane never repeats a sentence) and a button naming the download and its size.

#### Scenario: Fresh install on a 16 GB Mac
- **WHEN** Settings › Models opens on a 16 GB Mac with no language model installed and the offer on
- **THEN** the section shows Qwen3.5-4B-MLX-4bit checked with "Recommended language model for this Mac." and "Download Qwen3.5-4B-MLX-4bit · 3.1 GB", and no Best block

### Requirement: Service states are visible
A main model unloaded under memory pressure SHALL read "On disk · unloaded to free memory · loads when needed". After the service restarted for any other reason, the main model row SHALL read "Halo's model service restarted; it loads <model> again when needed."

#### Scenario: After critical pressure
- **WHEN** the service exited under critical memory pressure and Settings › Models is open
- **THEN** the main model's row reads "On disk · unloaded to free memory · loads when needed"

### Requirement: Reviewable renders of the new screens
Every new Settings state in this change, gated or not, SHALL be registered in `App/WindowSnapshot.swift` so `make snapshots` renders it as a whole window in light and dark, with popover, sheet and confirmation content in their own fixture windows. Gold SHALL NOT appear in the new rows except the verified SHA-256 hallmark. The Settings window SHALL keep its content size for every pane, and the new rows SHALL fit it without truncation.

#### Scenario: Snapshot registry
- **WHEN** `make snapshots` runs
- **THEN** it writes light and dark PNGs for the offer-off state, the Language models rows, the download phases (with a scrolled variant so every phase row shows), a download refused for disk and a speed check, the no-model row, the 16 GB and 8 GB states, the stacked error and service states (top and scrolled), the switch popover, the catalog sheet and the Remove confirmation

### Requirement: About credits the language model libraries
Settings › About SHALL list each library the language model service ships with and its license: mlx-swift-lm (MIT license), swift-transformers, swift-jinja and swift-collections (Apache License 2.0) and yyjson (MIT license).

#### Scenario: Opening About
- **WHEN** Settings › About opens
- **THEN** it lists mlx-swift-lm, swift-transformers, swift-jinja, swift-collections and yyjson with their licenses
