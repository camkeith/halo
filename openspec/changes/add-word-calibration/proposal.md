# Change: add-word-calibration

## Why

Halo matches dictionary words by spelling, by a phonetic key, by "Sounds like" spellings and, in English, by sound. It does not know how the speech model mishears one particular person. Reading general calibration sentences would not help, because the speech model cannot be retrained on the Mac. Finding what Halo hears when this person says their own words, and saving it as a "Sounds like" spelling, does.

## What Changes

- **Teach Halo your words.** A small window asks for up to five names, companies, products or jargon words, puts them into two or three short sentences to read aloud, shows what Halo heard where each word should be, and saves the mishearings as Sounds like spellings. Then the person reads one more sentence and sees whether the words now come out right.
- **Say It.** The same thing for one word, from its row in Settings › Dictionary: two short takes, the same review, the same check.
- Home shows a quiet offer once. It does not come back after it is dismissed or after a session. Settings › Dictionary keeps the entry point.
- A save is one change with Undo. Spellings learned this way appear under the Learned filter as "From Teach Halo". Undoing a save also stops Halo from learning those pairs again.
- A mishearing that is an everyday word or name, or a phrase of them, is shown but off by default, with what it would do.
- Sentences are in English for now; in other languages the person says each word alone.
- The opt-in recall harness gains a same-speaker comparison.

## Out of scope

- Voice embeddings, and a language model that chooses between words that sound the same.
- An onboarding step.
- Sentences in other languages, until native speakers have checked them.
- Telling words apart that differ only in symbols ("C++" and "C#").
- Retraining or adapting the speech model.

## Impact

- New spec: `word-calibration`.
- Affected code: `HaloCore/Personalization/Calibration*.swift`, `HaloData` (one write, its undo, one clear condition), `App/Calibration/`, `HaloUI/Calibration/`, the Dictionary pane, Home's top inset, `Evals/personalization/`.
- No migration, no new dependency, no network call.
- Privacy Policy: the take's audio is held in memory and discarded.
