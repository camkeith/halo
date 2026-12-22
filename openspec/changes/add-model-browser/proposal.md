# Change: add-model-browser

## Why

Halo lists five language models it picked and tested. Someone who wants another one cannot add it: See All shows only Halo's own models, and Ask, summaries and the service accept nothing else. The owner asked on December 4 to search Hugging Face, add a model with a test, and see a leaderboard with fit and speed.

## What Changes

Four slices, each merged on its own, in this order:

1. **Add a model by name.** Settings › Models gets **Add a Model…**. Type `publisher/model`, choose Review, and Halo reads the model's description from Hugging Face and says, before any large download, whether it can run, how much memory and disk it needs, and under which license it comes. Download then uses the existing queue, checksums, quick check and speed check. A model that passes can answer in Ask, and can be the main model, which also writes meeting summaries.
2. **Search Hugging Face.** The same sheet gets Search and Show Popular, over models in the format Halo runs.
3. **Test on This Mac.** A button runs 12 short questions and one sample meeting through the same prompts Ask and summaries use, and shows how many came out right. It works for Halo's models too, so the numbers can be compared.
4. **Compare.** The See All sheet becomes one table of every language model, Halo's and yours, with memory fit, speed, Halo's lab results and this Mac's test results.

Slices 1 and 2 are built and hidden until something in Halo can use an added model (design L2).

Nothing is sent to Hugging Face until the person presses Search, Show Popular, Review or Download. Offline blocks all four.

## Out of scope

- Importing a model folder, GGUF files, converting models, other model servers, private or gated repositories, and signing in to Hugging Face.
- Update checks. To move to a newer revision, remove the model and add it again.
- Your own models for dictation, cleanup, search by meaning or speech.
- Artificial Analysis scores in the app (design D10).
- Testing tool use. Ask uses no tools today; `agent-tools` decides which models can use them and can add a part to the test when it ships.
- Any change to which model Halo recommends.

## Impact

- New capability: `model-browser`.
- Depends on `feature/engine-qwen4` (engine pins, `KVGeometry` with Qwen4, file-backed lookup tables, the five-model registry). Build on it, not on `next-base`.
- The quick check changes for every language model: it no longer needs tools in the chat template, it tests a system message, and it stops on a model that crashes the service or can never fit (design D8, D13).
- Code: `HaloCore` (model record, config reading, request contract, test fixtures and scoring), `HaloModels` (Hugging Face search and review), `HaloML` (`ModelManager` accepts the request's model and lets other work go before a test; `QuickCheck`), `HaloUI` (two sheets, row actions), `App/LanguageModels`, `App/Ask` lookups.
- No database table, no migration, no new dependency, no new XPC method.
- Privacy Policy and Terms change in slices 1, 2 and 3.
- Replaces `feature/add-model-browser`, which is not merged (design D1).
