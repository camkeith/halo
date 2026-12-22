# Proposal: add-writing-styles-and-languages

## Why

Halo writes the same way everywhere. A text to a friend gets the same capitals and final period as an email to a client, because `cleanup.style` is one setting for the whole Mac. The owner asked for a context dependent style, for writing formal emails or texting friends, for Halo to learn the style of each of those situations over time, and for multiple language preferences that Halo remembers. Today there is one dictation language (`dictation.language`): someone who writes English at work and Spanish on WhatsApp changes it by hand each time.

## What Changes

This change ships the first three slices of the styles and languages plan.

1. **Style by kind of writing.** Email, Work chat, Personal messages and Everywhere else each have a style: Standard, Casual or Very casual, what happens to the final period, and lowercase sentence starts. Halo knows the common apps and the owner can move an app to another kind. Emails get their greeting and sign-off on their own lines. Code editors and terminals stay under Keep my wording in and get no style at all.
2. **Languages per app.** The owner adds other languages to their main one. Choosing a language in the Halo menu or the notch, or pressing the new Switch language shortcut, applies to the app in front and is remembered for it, with Undo. With two or more languages the floating bar and the notch show which one is in use.
3. **Learning.** Halo notices when the owner keeps removing (or adding back) the final period, or keeps changing capitals at sentence starts, in one kind of writing. After the same change on different days it writes that way and says so, with Undo. The owner's own choice always wins.

New capabilities: `writing-styles`, `dictation-languages`. Modified: `dictation-session`, `dictation-cleanup` and `dictation-settings`.

## Impact

- One new table, `writing_sign` (slice 3). Owner choices are preferences, like today's cleanup and language settings.
- No new dependency, model, network request, permission or GPU work.
- `DictationController.swift` belongs to another track while this change is built. Everything works without an edit to it except four things, which ship with its hook (design.md, Lead decisions 9): the period put back between two dictations, signs read from the same field, the style codes on the `dictation done` line, and the Switch language shortcut.
- Existing setting kept: an owner who already picked Casual or Very casual keeps it in every kind.
- Privacy Policy, README.md, CLAUDE.md, DESIGN.md and the package guides change with the slices that need it.

## Out of scope

- Detecting the spoken language. `dictation-session` keeps "Halo SHALL NOT detect the language."
- Rewording into another register. Cleanup never changes what was said.
- Websites in a browser (slice 4) and the learned-habits graph (slice 5), which follow in `feature/sites-style-graph`.
- A style or language per person, conversation or website address, free-text style notes, switching language in the middle of a dictation, emoji.
- Agent memory. Writing habits are not facts for Ask and do not go there.
