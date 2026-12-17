## Why

A transcript redo can invalidate segment identifiers and flattened Ask offsets. Meeting notes need reliable evidence before users can rely on decisions or track commitments.

## What Changes

- Anchor transcript spans across revisions and expose them in Notes and Ask.
- Generate local, versioned summaries from templates with cited decisions and actions.
- Connect the meeting editor, Action items Board, graph, export and permanent redaction.

## Capabilities

### New Capabilities

- `meeting-notes` covers meeting evidence, summaries and synchronized tasks.

### Modified Capabilities

None.

## Impact

Depends on meeting transcription, Notes and local inference. Extends HaloData, HaloUI, App and G0, and adds explicit per-meeting Markdown and PDF exports. Supplies evidence for downstream context retrieval. [Synthesis rows 13, 15a, 16 and 17](../../../docs/research/00-synthesis.md#10-ordered-openspec-changes-for-v1)
