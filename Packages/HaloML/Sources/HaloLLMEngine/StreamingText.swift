import Foundation

/// Turns a growing token list into text events (add-ask D4). Each time it may emit, it decodes every token so far
/// and returns what follows the text already sent, holding back a trailing U+FFFD (a UTF-8 sequence split across
/// tokens) until the next token completes it. It emits at most once per `interval` on the injected clock; `flush`
/// returns the rest at the end, so the concatenated events equal the final decode.
struct StreamingText {
    static let interval: Duration = .milliseconds(50)

    private let decode: ([Int]) -> String
    private let now: @Sendable () -> ContinuousClock.Instant
    private var tokens: [Int] = []
    /// Scalars already sent. Compared by scalar, not by character, so a combining mark that arrives after its base
    /// letter does not break the prefix.
    private var sent: [Unicode.Scalar] = []
    private var lastEmit: ContinuousClock.Instant?

    init(decode: @escaping ([Int]) -> String, now: @escaping @Sendable () -> ContinuousClock.Instant) {
        self.decode = decode
        self.now = now
    }

    /// Adds one generated token; returns new stable text when the interval has passed since the last event.
    mutating func append(_ token: Int) -> String? {
        tokens.append(token)
        let current = now()
        if let lastEmit, current - lastEmit < Self.interval { return nil }
        guard let text = take(final: false) else { return nil }
        lastEmit = current
        return text
    }

    /// Everything not yet sent, or nil when nothing is left.
    mutating func flush() -> String? {
        take(final: true)
    }

    private mutating func take(final: Bool) -> String? {
        var scalars = Array(decode(tokens).unicodeScalars)
        if !final {
            while scalars.last == "\u{FFFD}" { scalars.removeLast() }
        }
        // A decode that rewrote text already sent cannot be taken back; the final reply carries the whole text.
        guard scalars.count > sent.count, scalars.starts(with: sent) else { return nil }
        var suffix = String.UnicodeScalarView()
        suffix.append(contentsOf: scalars[sent.count...])
        sent = scalars
        return String(suffix)
    }
}
