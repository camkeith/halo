# Spec Delta: model-browser

## ADDED Requirements

### Requirement: Nothing is sent before an action
Halo SHALL contact Hugging Face for models only when the person chooses Search, Show Popular, More, Review, Download, Resume or Re-download, or when Halo finishes a download they already chose. Opening a sheet, typing and pasting SHALL send nothing. Offline SHALL block every one of these actions and SHALL cancel one in progress.

#### Scenario: Opening and typing
- **WHEN** the person opens Add a Model, types a name and closes the sheet
- **THEN** no network request is made

#### Scenario: Offline during a review
- **WHEN** Offline is turned on while a review is running
- **THEN** the review is cancelled, its result is not used, and the sheet says Halo is offline

### Requirement: Offered only when it is of use
Halo SHALL NOT offer Add a Model while nothing in Halo can use an added model. The Privacy Policy, the Terms, Settings › Privacy and the website SHALL describe the model search as part of the build only while it is offered. A model that was added SHALL keep its row and its Remove either way.

#### Scenario: The offer is off
- **WHEN** nothing in Halo can use an added model
- **THEN** Settings › Models shows no Add a Model, and no text says that Halo searches Hugging Face

### Requirement: Review before download
Halo SHALL resolve a repository to one commit and, at that commit, read its file list and small settings files before it offers a download. It SHALL show the repository, the commit, the license as the publisher states it, the download size, and the memory the model needs on this Mac. It SHALL download only weight files whose SHA-256 the publisher's file list gives, and the named settings files.

#### Scenario: A common MLX model
- **WHEN** the person reviews a 4-bit model converted with mlx-lm, whose `config.json` has both `quantization` and `quantization_config`
- **THEN** Halo offers the download with its size, license and memory need

#### Scenario: A model Halo cannot run
- **WHEN** the repository has an unsupported model type, needs its own code, is private or gated, has no chat template, or lacks a checksum for a weight file
- **THEN** Halo says which of these it is, offers no download and has fetched no weight file

#### Scenario: Weight files that are not there
- **WHEN** the repository's weight index names a file the repository does not have
- **THEN** Halo says so, asks for another version of the model and offers no download

#### Scenario: A name that does not exist
- **WHEN** Hugging Face answers that there is no such model, or answers 401
- **THEN** Halo says it couldn't find a public model with that name and asks the person to check the spelling

#### Scenario: A model Halo already lists
- **WHEN** the person reviews a repository that Halo ships or that is already added, in any letter case
- **THEN** Halo points to the existing row and adds nothing

### Requirement: Memory fit
Halo SHALL judge an added model by the same memory rule as its own models and SHALL offer no download for one that cannot fit. For a model type whose lookup tables stay on disk, Halo SHALL present its figure as an upper bound and SHALL leave the decision to the load.

#### Scenario: Too large
- **WHEN** a dense model needs 24.1 GB on a 32 GB Mac whose budget is 20.8 GB
- **THEN** the review says both figures and offers no download

#### Scenario: Lookup tables
- **WHEN** a Qwen4 build's files alone are larger than the budget
- **THEN** the review says what it needs at most and still offers the download

#### Scenario: It can never load
- **WHEN** the downloaded model needs more memory than this Mac's graphics processor can hold
- **THEN** its quick check fails at once with both figures, and the checks of other models go on

### Requirement: An added model can do Halo's work
An added model that is installed and passed the quick check SHALL be offered for Ask and as the main model, and the main model SHALL write meeting summaries. Halo SHALL NOT make an added model the main model while one of its own models is installed and passed, and SHALL NOT name it Best for this Mac.

#### Scenario: Chosen for Ask
- **WHEN** the person chooses an added model in Settings › Ask and asks a question
- **THEN** that model writes the reply, and the reply names it

#### Scenario: No tools in its template
- **WHEN** an added model's chat template has no tools but takes a system message and stops its turn
- **THEN** it can pass the quick check and answer in Ask

#### Scenario: Names
- **WHEN** an added model wrote a reply or a summary
- **THEN** its name shows without its commit, also after the model was removed

#### Scenario: Not chosen
- **WHEN** an added model passes its checks while Qwen3.5-9B is the main model
- **THEN** Qwen3.5-9B stays the main model and Ask's model does not change

#### Scenario: Mismatched request
- **WHEN** a request's model and its expected id differ, or the model's description is malformed
- **THEN** the service refuses the request and loads nothing

### Requirement: Added models survive a relaunch
Halo SHALL keep added models, their downloads and their results across launches without opening the library, and SHALL restore an unfinished download as paused.

#### Scenario: Cancelled download
- **WHEN** the person cancels an added model's download
- **THEN** its row stays, with Download and Remove

#### Scenario: Locked library
- **WHEN** Halo starts and the library cannot be opened
- **THEN** Settings › Models still lists the added models

### Requirement: Removing an added model
Remove SHALL delete an added model's files, its entry and its results after a confirmation that says so. When it was the main model, Halo SHALL use the next installed model that passed, its own models first.

#### Scenario: Remove the main model
- **WHEN** the person removes an added main model while Qwen3.5-4B is installed and passed
- **THEN** the row disappears and Qwen3.5-4B becomes the main model

### Requirement: The quick check matches Halo's use
The quick check after a language model download SHALL use a system message, a conversation of several turns and the model's own turn end, and SHALL NOT require tools in the chat template. A model that fails it SHALL NOT answer in Ask or become the main model.

#### Scenario: A template that refuses a system message
- **WHEN** a downloaded model's template raises an error on a system message
- **THEN** the quick check fails and the row says its chat template doesn't render a conversation Halo uses

### Requirement: A crashing model stops being tried
After two crashes of the language model service during one model's checks, Halo SHALL record a failed check for that model, revision and engine and SHALL stop retrying it. Stops caused by memory pressure SHALL NOT count.

#### Scenario: Crash on load
- **WHEN** a model's quick check ends twice because the service crashed
- **THEN** the row says it stopped Halo's model service twice, and no further check starts for that revision on that engine

### Requirement: Search Hugging Face
Halo SHALL search Hugging Face for MLX models by the typed words, and SHALL list popular ones on request. Results SHALL show the repository name and its monthly downloads and SHALL lead to the review. Halo SHALL NOT load pictures or model cards and SHALL NOT log the words.

#### Scenario: Search and review
- **WHEN** the person searches, then chooses a result
- **THEN** that repository is reviewed as if its name had been typed

#### Scenario: Rate limited
- **WHEN** Hugging Face answers 429 to More
- **THEN** the rows already shown stay, and the sheet says to try again later

### Requirement: Test on this Mac
Halo SHALL run, only on request, a fixed test of 12 questions and one sample meeting through the same prompts and checks Ask and meeting summaries use. It SHALL report counts, SHALL keep no answer, and SHALL say that a small difference means little. It SHALL wait for dictation, recordings, replies and summaries, and SHALL leave the main model selection unchanged.

#### Scenario: A question during a test
- **WHEN** the person asks the main model a question while another model is being tested
- **THEN** the question is answered first, and the test goes on afterwards

#### Scenario: A finished test
- **WHEN** the test of a model ends
- **THEN** the row shows the right answers out of 12, the tasks found out of 6 and any extra tasks

#### Scenario: Cancelled
- **WHEN** the person cancels, or quits Halo, during a test
- **THEN** no result is stored and an earlier one stays

#### Scenario: New engine
- **WHEN** an update changes the engine or the test
- **THEN** the old result is not shown and the test is offered again

### Requirement: Compare language models
Halo SHALL list every language model it knows, its own and added ones, in one table with memory fit, speed, Halo's lab results and this Mac's test results. Lab and local results SHALL be separate. A measured speed SHALL be told apart from an estimate. The table SHALL say how it is ordered.

#### Scenario: Mixed evidence
- **WHEN** a tested Halo model, a tested added model and an untested model all fit
- **THEN** the two tested here come first by their local result, the untested one follows, and its test column says Not tested

#### Scenario: Opening the table
- **WHEN** the person opens Compare
- **THEN** no network request is made and no check starts
