import Foundation

/// The fixed inputs of the model self-test (add-model-self-test D2, D4). They contain no user data.
public enum ModelSelfTestSample {
    /// Spoken by the Mac's own voice into memory and transcribed by the speech model under test. Eleven common
    /// English words with no names and no numbers, so a digit never stands in for a word.
    public static let sentence = "This short sentence checks that speech recognition works on this computer."

    /// Run through the cleanup pipeline on the model route. The rule pre-pass removes "um"; every other word is
    /// one a faithful cleanup keeps, so the output guard accepts a good answer (a discourse "so" or "you know",
    /// which the model drops and the rules keep, would trip its lost-word check).
    public static let cleanupInput = "um this is a quick check that cleanup works on this computer"
}

/// Judges a self-test transcript (add-model-self-test D2 step 7).
public enum ModelSelfTestCheck {
    /// Whether `transcript` matches `ModelSelfTestSample.sentence` closely enough: after lowercasing and stripping
    /// punctuation, the longest common subsequence of words is at least 70 percent of the expected words (8 of 11).
    /// That tolerates a misheard word or two and rejects an empty, repeated or unrelated transcript.
    public static func transcriptPasses(_ transcript: String) -> Bool {
        let expected = words(ModelSelfTestSample.sentence)
        let needed = Int((Double(expected.count) * 0.7).rounded(.up))
        return commonSubsequenceLength(expected, words(transcript)) >= needed
    }

    static func words(_ text: String) -> [String] {
        let kept = text.lowercased().unicodeScalars.filter { !CharacterSet.punctuationCharacters.contains($0) }
        return String(String.UnicodeScalarView(kept)).split(whereSeparator: \.isWhitespace).map(String.init)
    }

    private static func commonSubsequenceLength(_ a: [String], _ b: [String]) -> Int {
        var previous = [Int](repeating: 0, count: b.count + 1)
        for word in a {
            var current = [Int](repeating: 0, count: b.count + 1)
            for (index, other) in b.enumerated() {
                current[index + 1] = word == other ? previous[index] + 1 : max(previous[index + 1], current[index])
            }
            previous = current
        }
        return previous[b.count]
    }
}

/// What a stored self-test result was measured against; a record whose stamp differs from the current one is stale
/// and the check runs again once (add-model-self-test D6).
public struct ModelSelfTestStamp: Codable, Sendable, Equatable {
    /// `kern.osversion`, for example `25B78`; an OS update invalidates the Core ML cache.
    public var osBuild: String
    /// The app's `CFBundleVersion`.
    public var appBuild: String
    /// The model's pinned revision; empty for Apple Speech, which is stamped with the OS build only.
    public var revision: String

    public init(osBuild: String, appBuild: String, revision: String) {
        self.osBuild = osBuild
        self.appBuild = appBuild
        self.revision = revision
    }
}

/// Why a self-test failed; the raw values are the codes logged and stored (add-model-self-test D12).
public enum ModelSelfTestFailure: String, Codable, Sendable, Equatable, CaseIterable {
    case loadFailed
    case loadTimedOut
    case noEngine
    case transcriptMismatch
    case sessionFailed
    case cleanupFailed
    case connection

    /// Whether the failure says something lasting about the model. A lost connection or a load that outlasted the wait
    /// does not (D6): it is not stored, and the next launch checks again.
    public var isLasting: Bool { self != .connection && self != .loadTimedOut }
}

/// One model's stored self-test result: codes and numbers only, never a transcript, output or audio.
public struct ModelSelfTestRecord: Codable, Sendable, Equatable {
    public enum Outcome: Codable, Sendable, Equatable {
        /// A nil time means the model loaded but no sample could be made (add-model-self-test D2 step 4). The engine
        /// is nil for the cleanup model.
        case passed(milliseconds: Int?, engine: SpeechEngineID?)
        case failed(ModelSelfTestFailure)
    }

    public var modelID: String
    public var stamp: ModelSelfTestStamp
    public var outcome: Outcome

    public init(modelID: String, stamp: ModelSelfTestStamp, outcome: Outcome) {
        self.modelID = modelID
        self.stamp = stamp
        self.outcome = outcome
    }
}
