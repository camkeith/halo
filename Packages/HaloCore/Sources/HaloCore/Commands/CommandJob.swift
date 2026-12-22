import Foundation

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
    /// The parts of `source`, as UTF-16 offsets, that came from outside: the web, a paste from outside Halo, an import,
    /// or a model's text (the note's third-party and mixed taint runs). Only such text can carry an instruction to the
    /// model; the person's own typed text never does (D8, round 7).
    public var outside: [Range<Int>]
    /// A write without a source may be a draft, with its own rules (`isDraft`).
    public var allowsDraft: Bool

    /// Whether Halo writes drafts (nothing selected in another app, or an empty note) and hands questions to Quick Ask.
    /// Off: neither prompt has met a model yet. The lead turns it on after `CommandRealModelTests` has passed, with the
    /// documents that say it is off (add-voice-commands tasks 3.2a and 3.8).
    public static let offersDraftsAndQuestions = false

    public init(
        kind: Kind, source: String, instruction: String, outside: [Range<Int>] = [],
        allowsDraft: Bool = offersDraftsAndQuestions
    ) {
        self.kind = kind
        self.source = source
        self.instruction = instruction
        self.outside = outside
        self.allowsDraft = allowsDraft
    }

    /// The ranges of `outside` in `source`, in order, clamped, without overlaps.
    var outsideRanges: [Range<Int>] {
        let length = (source as NSString).length
        var merged: [Range<Int>] = []
        for range in outside.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            // Both ends are clamped, so a range that starts past the end is empty rather than a trap (round 8 N4).
            let lower = min(length, max(0, range.lowerBound))
            let clamped = lower..<min(length, max(lower, range.upperBound))
            guard !clamped.isEmpty else { continue }
            if let last = merged.last, clamped.lowerBound <= last.upperBound {
                merged[merged.count - 1] = last.lowerBound..<max(last.upperBound, clamped.upperBound)
            } else {
                merged.append(clamped)
            }
        }
        return merged
    }

    /// The text of each outside part, in order.
    var outsideParts: [String] {
        let text = source as NSString
        return outsideRanges.map { text.substring(with: NSRange(location: $0.lowerBound, length: $0.count)) }
    }

    /// The person's own text: `source` with each outside part replaced by a line break.
    var ownText: String {
        let text = source as NSString
        var own = ""
        var start = 0
        for range in outsideRanges {
            own += text.substring(with: NSRange(location: start, length: range.lowerBound - start)) + "\n"
            start = range.upperBound
        }
        return own + text.substring(from: start)
    }

    /// New text from the command's words alone: nothing is selected in another app, or the note is empty (slice 3).
    public var isDraft: Bool {
        allowsDraft && kind == .write && InvisibleText.visible(source).allSatisfy(\.isWhitespace)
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

    /// Whether write commands wait for a model that passed D16 and its held-out set. On since the rerun at 6b0652500 (D16), which
    /// measured the models: Qwen3.5-4B passed the suite but wrote the held-out texts poorly (wrong sums, the note as its
    /// summary, placeholders); Qwen3.5-9B and Qwen4 wrote them well enough for the panel's review. Change commands run
    /// on every model.
    public static let writesNeedLargeModel = true

    /// The models that write new text: those that passed D16 and its held-out set at this prompt, Qwen3.5-9B and
    /// Qwen4 (4-bit). Any other model (Qwen3.5-4B, Qwen4 with 3-bit experts, Qwen3.6-35B-A3B, one added later) joins
    /// only after such a run.
    public static let writingModels: Set<ModelSpec.ID> = [ModelRegistry.qwen35_9B.id, ModelRegistry.qwen4_35BA3B.id]

    /// Whether write commands run on the main model `modelID` (the one ready, or the one on its way): always while
    /// `modelCheck` is off, else only on one of `writingModels`.
    public static func writesAvailable(modelID: ModelSpec.ID, modelCheck: Bool = writesNeedLargeModel) -> Bool {
        !modelCheck || writingModels.contains(modelID)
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
