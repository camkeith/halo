# Spec Delta: model-store

## ADDED Requirements

### Requirement: Qwen4 builds are pinned and Qwen3.6 stays installable
The language model list SHALL also pin `Thuul/Qwen4-35B-A3B-mlx-3bit-dwq` at `1340543274dcdf88e1f43613c3b801619e3585b1` and `mlx-community/Qwen4-35B-A3B-4bit-text` at `a273992c21ffb7ce7fdfd67c360a6497d5bb364f`, with the size and SHA-256 of every file the text path reads, and SHALL keep the three earlier pins.

#### Scenario: Totals
- **WHEN** the registry is read
- **THEN** the language model list holds five models, and the two Qwen4 builds have 13 files each, totalling 28,842,837,473 and 31,275,327,258 bytes

#### Scenario: An installed Qwen3.6
- **WHEN** Halo starts on a 48 GB Mac whose main model is an installed Qwen3.6-35B-A3B
- **THEN** it stays the main model, and the recommendation names Qwen4-35B-A3B
