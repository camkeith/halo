import Foundation

/// Words, figures and timing rules for a model's check on this Mac, shared by the onboarding ledger and
/// Settings › Models (add-model-self-test design.md D8, D9).
public enum ModelCheckCopy {
    public static let checkAgainTitle = "Check Again"
    /// The queued row's VoiceOver value.
    public static let waiting = "Waiting to check on this Mac"
    /// The checking row's VoiceOver value and Settings status.
    public static let checking = "Checking on this Mac"
    public static let useParakeetV2 = "Use Parakeet TDT v2"
    public static let useAppleSpeech = "Use Apple Speech"
    public static let appleSpeechHelp = "Apple Speech also runs on this Mac."

    /// A checking row keeps its previous look this long, so a fast check does not flicker.
    public static let trackDelay: TimeInterval = 0.3
    /// The elapsed timer shows from this many seconds into a check.
    public static let timerDelay: TimeInterval = 3

    /// Whether a check that started `elapsed` seconds ago draws its track yet.
    public static func showsTrack(elapsed: TimeInterval) -> Bool { elapsed >= trackDelay }

    /// Whether a check that started `elapsed` seconds ago shows its elapsed timer yet.
    public static func showsTimer(elapsed: TimeInterval) -> Bool { elapsed >= timerDelay }

    /// "0.07 s": the measured time, two decimals, like Try it's hallmark.
    public static func seconds(_ value: Double) -> String { String(format: "%.2f s", value) }

    /// The help tag and VoiceOver value of a passed check with a measured time.
    public static func passedHelp(seconds value: Double, cleanup: Bool) -> String {
        let figure = String(format: "%.2f seconds", value)
        let what = cleanup ? "for the cleanup model to answer" : "from end of speech to text"
        return "Checked on this Mac with a built-in sentence; nothing was recorded. \(figure) \(what)."
    }

    /// The help tag of a fallback button, when it has one.
    public static func fallbackHelp(_ title: String) -> String? {
        title == useAppleSpeech ? appleSpeechHelp : nil
    }

    /// An engine name with no-break spaces, so a wrapped sentence never splits "Parakeet TDT v2" across lines.
    public static func unbroken(_ name: String) -> String {
        name.replacingOccurrences(of: " ", with: "\u{00A0}")
    }

    /// The figure's tail as set after the words, " · 0.31 s" with no-break spaces, so a wrapped sentence never
    /// leaves the separator at a line's end or splits the time from its unit.
    public static func figureTail(_ figure: String) -> String {
        "\u{00A0}·\u{00A0}\(figure.replacingOccurrences(of: " ", with: "\u{00A0}"))"
    }

    /// Splits a sentence that ends in a measured time ("..., so dictation uses Parakeet TDT v2 · 0.31 s") into the
    /// words and the figure, so the figure can be set in Martian Mono. Nil figure when the sentence has none.
    public static func splitFigure(_ sentence: String) -> (words: String, figure: String?) {
        guard let range = sentence.range(of: " · ", options: .backwards) else { return (sentence, nil) }
        let tail = sentence[range.upperBound...]
        guard tail.hasSuffix(" s"), Double(tail.dropLast(2)) != nil else { return (sentence, nil) }
        return (String(sentence[..<range.lowerBound]), String(tail))
    }
}
