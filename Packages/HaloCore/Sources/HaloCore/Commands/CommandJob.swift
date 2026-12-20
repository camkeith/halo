/// Why a command cannot run. Text is never cut to fit (add-voice-commands D5).
public enum CommandRefusal: Hashable, Sendable {
    case noInstruction, instructionTooLong, sourceTooLong
}

/// What one command does: change the selected text, or write something new from the whole note (D5).
public struct CommandJob: Sendable, Equatable {
    public enum Kind: Sendable, Equatable { case change, write }

    public var kind: Kind
    public var source: String
    public var instruction: String

    public init(kind: Kind, source: String, instruction: String) {
        self.kind = kind
        self.source = source
        self.instruction = instruction
    }

    static let instructionWords = 300
    static let instructionTokens = 600
    static let changeWords = 1_500
    static let changeTokens = 3_000
    /// Kept free for the system text and the tags. `CommandPromptTests` holds both system texts to it.
    static let promptTokens = 1_000

    /// The reply's limit. A short source still gets room to be expanded.
    public var maxTokens: Int {
        switch kind {
        case .change: min(4_096, max(1_024, 2 * Self.tokens(source) + 200))
        case .write: 2_048
        }
    }

    /// Whether write commands wait for a Mac of 32 GB or more (D16 at eb76fe063: Qwen3.5-4B, the 16 GB default, wrote
    /// 18 of 24 cases). Off until the rerun with the held-out set decides; change commands run on every Mac.
    public static let writesNeedLargeTier = false

    /// Whether this Mac runs write commands: always while `tierCheck` is off, else from the 32 GB tier up. An
    /// unreadable memory size counts as the smallest tier, as the model recommendation does.
    public static func writesAvailable(memoryBytes: UInt64?, tierCheck: Bool = writesNeedLargeTier) -> Bool {
        guard tierCheck else { return true }
        switch HardwareModelTiers.recommend(memoryBytes: memoryBytes ?? 0).tier {
        case .gigabytes32, .gigabytes48: return true
        case .essentials, .gigabytes16, .gigabytes24: return false
        }
    }

    public static func refusal(for job: CommandJob, contextTokens: Int) -> CommandRefusal? {
        let instruction = tokens(job.instruction)
        guard !InvisibleText.visible(job.instruction).allSatisfy(\.isWhitespace) else { return .noInstruction }
        guard CleanupRouting.wordCount(job.instruction) <= instructionWords, instruction <= instructionTokens else {
            return .instructionTooLong
        }
        let source = tokens(job.source)
        if job.kind == .change {
            guard CleanupRouting.wordCount(job.source) <= changeWords, source <= changeTokens else {
                return .sourceTooLong
            }
        }
        return source + instruction + job.maxTokens + promptTokens <= contextTokens ? nil : .sourceTooLong
    }

    /// `AskPrompt`'s estimate, except that a Chinese, Japanese or Korean character counts as one token: words cannot
    /// measure text without spaces.
    static func tokens(_ text: String) -> Int {
        var dense = 0
        var other = 0
        for character in text {
            if character.unicodeScalars.first.map(isDense) == true { dense += 1 } else { other += 1 }
        }
        return dense + Int((Double(other) / AskPrompt.charactersPerToken).rounded(.up))
    }

    static func isDense(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x3005...0x3007, 0x3040...0x30FF, 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xAC00...0xD7AF, 0xF900...0xFAFF,
            0x20000...0x323AF:
            true
        default: false
        }
    }
}
