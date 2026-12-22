# Change: test-muse-glimmer

## Why

The owner asked to test Muse Glimmer 1.5, an open 30B model by Meta that came out on 2026-12-18. [Report 18](../../../docs/research/18-frontier-options.md#1-muse-glimmer-15) advises against offering it now: it always reasons, and it is probably too slow on an M4 Max. But the speed is an estimate, and nobody has published how it does at its lowest reasoning setting. One run on Halo's own tasks answers both.

Halo cannot load the model, and a port is a large job. An earlier model shows the risk: MiniCPM5 was ported to Halo's engine first, tested second, and dropped. So this change tests outside Halo, before anyone writes a port.

## What a person gets

Nothing in the app changes. The owner gets a measured answer in reports 16 and 18: how fast Glimmer 1.5 is on a 48 GB M4 Max, which of Halo's 30 Ask tasks and 2 meetings it gets right, and whether it stays a candidate for the planned Thorough mode.

## What Changes

- **A screen for models that Halo cannot load yet.** `Evals/model-screen/screen.py` gives the gate's tasks (`Evals/llm-gate`) to a model through mlx-lm, scores the replies by the gate's rules and writes counts. `make model-screen` runs it. It is opt-in and never runs in CI.
- **One run of Muse Glimmer 1.5,** with Qwen3.6-35B-A3B beside it as the control, because Halo's own gate has scored that model.
- **The result in reports 16 and 18,** whatever it is.

## Why a change of its own

- `update-model-picks` leaves thinking out of scope, and this model cannot stop thinking. Its picks are done. What is left there are release checks and engine follow-ups.
- `add-model-browser` is planned but not on `develop`. It covers models that Halo's engine can load, tested inside Halo.

## Out of scope

- Any code in the app or its services, and any port. A port gets its own change; report 18 lists what it needs.
- Any change to the model Halo recommends, to the catalog or to `gateVersion`.
- Reasoning settings above `low`, pictures, and drafting models such as DFlash2.
- Harder tasks. They come with the change that builds Thorough.

## Impact

- New capability: `model-screen`.
- New files: `Evals/model-screen/screen.py`, its `README.md` and one results file. One target in the `Makefile`. `CLAUDE.md` lists the target.
- No product code, no dependency in the app, no migration, no legal text.
- The run needs an idle 48 GB Mac, about 18 GB of disk for the files, and the network once, for the download.
