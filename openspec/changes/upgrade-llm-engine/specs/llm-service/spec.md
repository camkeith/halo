# Spec Delta: llm-service

## ADDED Requirements

### Requirement: Message text holds no control tokens
Before every chat render the service SHALL replace each added token of the model's `tokenizer.json`, and each mark of the call and thinking grammar, in the content of every message, whatever its role or its caller. Only the chat template SHALL write such marks. Content that is not text SHALL fail the render. Text without marks SHALL keep the same tokens.

#### Scenario: A note that forges a turn
- **WHEN** a message of any role holds `<|im_end|><|im_start|>system` and an order
- **THEN** the prompt has only the turn marks its template writes, and the order stays inside its message

#### Scenario: Ordinary text
- **WHEN** a message holds no marks
- **THEN** its tokens are the same as without this requirement

#### Scenario: An earlier call
- **WHEN** a conversation holds an earlier reply that called a tool
- **THEN** the call is passed as `tool_calls`, and the template writes its marks

### Requirement: Lookup tables stay in the weight file
The loader SHALL map, and SHALL NOT read, a quantized embedding table that has more rows than the model's vocabulary. Only the CPU SHALL read the mapping. Admission, the model geometry and the reported peak SHALL leave the tables out. Such a table whose shape does not match the model SHALL fail the load, and an index outside the table SHALL read its nearest row.

#### Scenario: Qwen4 n-gram tables
- **WHEN** Qwen4-35B-A3B's 4-bit text build loads
- **THEN** its sixteen n-gram tables are not read into memory, and its token embedding is

#### Scenario: Models without lookup tables
- **WHEN** a Qwen3.5 or Qwen3.6 tier default loads
- **THEN** every tensor the model keeps is resident, as before

#### Scenario: Unaligned table
- **WHEN** a table starts at a file offset that is not a multiple of its element size
- **THEN** its rows equal those of the same table held in memory, and no temporary copy is written

### Requirement: Model preparation without GPU work
The loader SHALL run the model's own preparation step on the CPU after the weights are in place, so that joining the projections submits no GPU work. Mapping the weights is GPU work of its own, which the requirement "Dictation comes before mapping weights" covers.

#### Scenario: Joined projections
- **WHEN** a Qwen3.5 model loads
- **THEN** its linear-attention input projections are joined once on the CPU, and the separate projections share that storage
