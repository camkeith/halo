# Proposal: add-item-titles

## Why

A dictation's row is its first words, which often say nothing about it. A short title tells rows apart.

## What Changes

- Halo writes a title of two to seven words for a dictation longer than 40 characters, in the background, with the language model already loaded on this Mac.
- The Dictations list and detail show it. The words stay visible.
- Remove Halo's Title (with Undo) and Settings › General › Write short titles (off by default until title quality is measured).

This is slice 2 of the `add-notes-ai` plan, narrowed to dictations.

## Capabilities

### New Capabilities

- `item-titles`: short titles for dictations.

### Modified Capabilities

None.

## Impact

HaloCore, HaloData (migration `v50-item-titles`), HaloUI and App. No new dependency, download or network call. Privacy Policy and Terms text changes.

## Out of scope

Titles for meetings, chats and untitled notes; titles in Home, List, Calendar, library search, the command overlay and Trash; editable dictation titles; loading a model in order to write titles.
