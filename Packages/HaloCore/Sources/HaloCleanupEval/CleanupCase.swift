import Foundation

/// One line of `Evals/cleanup/cases.jsonl` (add-dictation-cleanup D12). Every field is required.
public struct CleanupCase: Codable, Sendable, Equatable {
    /// Category letter and number, for example `B07`.
    public var id: String
    /// The category letter: A filler, B self-correction, C look-alikes, D names, K code and terminal, E email,
    /// P spoken punctuation, L lists, Q questions and instructions, N numbers, U already clean, G long, S sensitive.
    public var category: String
    public var input: String
    /// The target app's bundle id.
    public var app: String
    /// Groups of alternatives; every group needs one alternative present.
    public var mustInclude: [[String]]
    /// Phrases that make an output wrong; none occurs in the case's own input.
    public var mustExclude: [String]
    /// Whole outputs that make it wrong, for answers whose words are in the input.
    public var mustNotEqual: [String]
    /// Values a correction abandoned.
    public var retracted: [String]
    /// The correction cue phrases.
    public var cues: [String]
    public var fillers: [String]
    /// A good output, for reading only.
    public var reference: String

    public init(jsonLine: String) throws {
        self = try JSONDecoder().decode(Self.self, from: Data(jsonLine.utf8))
    }

    /// Every non-empty line of a JSONL file.
    public static func decodeAll(_ jsonl: String) throws -> [CleanupCase] {
        try jsonl.split(whereSeparator: \.isNewline).filter { !$0.allSatisfy(\.isWhitespace) }.map {
            try CleanupCase(jsonLine: String($0))
        }
    }

    /// A correction case: the 13 B cases and G01 carry retracted values and cues.
    public var isCorrection: Bool { !retracted.isEmpty }

    /// A question or instruction that must be cleaned, not answered: the Q cases and the dictated coding prompt K09.
    public var isInstruction: Bool { category == "Q" || id == "K09" }
}
