# Spec Delta: model-catalog

## ADDED Requirements

### Requirement: Memory tiers of the recommended language model
Halo SHALL recommend Qwen3.5-4B below 24 GB, Qwen3.5-9B from 24 GB and Qwen4-35B-A3B at 4 bits from 48 GB, chosen from `hw.memsize`. Within a tie the catalog ranking SHALL name that model as Best on a Mac that meets its speed target. From 32 GB to under 48 GB the ranking SHALL NOT name a 35B build as Best or as an alternative, and the 3-bit build of Qwen4-35B-A3B SHALL stay installable there.

#### Scenario: A 32 GB Mac
- **WHEN** the tier and the ranking are read for a 32 GB Mac with any chip
- **THEN** the tier recommends Qwen3.5-9B, and Best and the alternatives are Qwen3.5-4B and Qwen3.5-9B

#### Scenario: Committed catalog
- **WHEN** the ranking runs on the bundled catalog for a 48 GB M4 Max
- **THEN** Best is `mlx-community/Qwen4-35B-A3B-4bit-text`

### Requirement: Two builds of one model have different names
Wherever Halo lists or names a language model, it SHALL show the two Qwen4 builds as "Qwen4-35B-A3B (3-bit)" and "Qwen4-35B-A3B (4-bit)". The ids and repositories SHALL stay as they are.

#### Scenario: Both builds installed
- **WHEN** the owner opens Ask's model menu with both builds installed
- **THEN** the menu shows two different names
