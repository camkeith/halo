# Vendored: Open ASR Leaderboard English text normalizer

- Source: https://github.com/huggingface/open_asr_leaderboard, folder `normalizer/`
- Commit: `4ac5ee1cc95ebfd61a942596578dab3b3b7e0a4f`
- Retrieved: 2026-12-07, from `https://raw.githubusercontent.com/huggingface/open_asr_leaderboard/4ac5ee1cc95ebfd61a942596578dab3b3b7e0a4f/`
- Changes: none. The files are unmodified byte copies; no formatting tool runs on them. `__init__.py` is an empty file added here so the folder imports as a package.
- License: Apache License 2.0, in `LICENSE` beside this file (the repository's license file at the same commit).
- Credit: the file header of `normalizer.py` reads "Copyright 2022 The OpenAI team and The HuggingFace Team. All rights reserved." Most of the code comes from OpenAI's Whisper normalizer.

SHA-256 (lint guard 14 `benchData` checks the two Python files against these values):

| File | SHA-256 |
|---|---|
| normalizer.py | 49110dd122205f5205cf286dde5ee1a27d55da1633c3034329c3f9bc806ca303 |
| english_abbreviations.py | 52997cc963e0bd6568d15554ad8d5fb0759f20f361483632a22f90d2d0e07db1 |
| LICENSE | 5ee13882fce0975f0ad3c3d5c2042af4896c2a669be2d6df5b3d256811267c85 |

`normalizer.py` imports the third-party `regex` package, which only the multilingual path calls. `Evals/asr-bench/shim/regex.py` stands in for it so the English path runs on the system Python, and raises an error if the multilingual path is ever called.

## Ported: kaldialign edit distance

`Evals/asr-bench/bench.py` contains a Python port of the compound-aware edit distance in kaldialign 0.12.0 (`extensions/kaldi_align.cpp`, tag `v0.12.0`, commit `06ac40f03c3d368932adf8536965a088d54189b1`, https://github.com/pzelasko/kaldialign), by Piotr Zelasko and the kaldialign contributors, licensed under the Apache License 2.0 (the terms in `LICENSE` beside this file). The port keeps the same costs and tie-breaking and holds a rolling window of rows instead of the full table; `make bench-golden` checks it against the real package.
