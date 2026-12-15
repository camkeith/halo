# Spec Delta: app-settings

## Purpose

Adds Settings › Ask and turns on the language model offer in Settings › Models now that Ask sends text to a language model.

## ADDED Requirements

### Requirement: Settings › Ask
Settings SHALL include an Ask pane with: Model (the main model by default, or another installed model whose quick check passed, or Get Model… when none), Ask from any app (⌃⌘K with Record Shortcut…), Start a new chat after (Never, 5, 15 or 60 minutes; default 15), Keep chats (Forever, 1 year, 90 days, 30 days; default Forever) with a line stating the storage chats use on this Mac, and Delete All Chats….

#### Scenario: Defaults on a new Mac
- **WHEN** the owner opens Settings › Ask for the first time
- **THEN** Model reads "Same as main model ({name})" or offers Get Model…, Start a new chat after is 15 minutes and Keep chats is Forever

#### Scenario: Chord refused
- **WHEN** macOS does not accept ⌃⌘K (the shortcut is not enabled after registering)
- **THEN** the pane reads "macOS didn't accept ⌃⌘K. Record another shortcut." with the recorder open

#### Scenario: Storage line
- **WHEN** chats and their attachments use 312 MB
- **THEN** the Keep chats row reads "Chats use 312 MB on this Mac"

### Requirement: Reset Settings covers Ask
Reset Settings SHALL return Model, Start a new chat after and Keep chats to their defaults, set Web search to None and remove the SearXNG address and the Exa key. It SHALL NOT delete chats.

#### Scenario: Reset Settings with web search set up
- **WHEN** the owner has chosen Exa or SearXNG and an Ask model, and uses Reset Settings
- **THEN** Web search is None, no address or key is kept, Model follows the main model, and no query can be sent

### Requirement: Language model offer is on
Settings › Models SHALL offer language model downloads, Best for this Mac and Use as Main Model… now that Ask uses a language model.

#### Scenario: Get Model from Ask
- **WHEN** the owner chooses Get Model… from Ask's notice
- **THEN** Settings › Models opens with this Mac's recommended language model row selected and its download labelled as leaving this Mac for huggingface.co
