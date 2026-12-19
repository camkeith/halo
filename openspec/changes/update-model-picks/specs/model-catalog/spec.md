# Spec Delta: model-catalog

## ADDED Requirements

### Requirement: Memory tiers of the recommended language model
Halo SHALL recommend Qwen3.5-4B below 24 GB, Qwen3.5-9B from 24 GB, Qwen4-35B-A3B with 3-bit experts from 32 GB and Qwen4-35B-A3B at 4 bits from 48 GB, chosen from `hw.memsize`. Within a tie the catalog ranking SHALL name that model as Best on a Mac that meets its speed target.

#### Scenario: 24 GB and 32 GB differ
- **WHEN** the tier is chosen for 24 GB and for 32 GB
- **THEN** the first recommends Qwen3.5-9B and the second Qwen4-35B-A3B with 3-bit experts

#### Scenario: Committed catalog
- **WHEN** the ranking runs on the bundled catalog for a 48 GB M4 Max
- **THEN** Best is `mlx-community/Qwen4-35B-A3B-4bit-text`
