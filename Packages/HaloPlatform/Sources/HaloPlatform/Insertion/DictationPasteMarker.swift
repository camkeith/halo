import AppKit
import CryptoKit

/// This launch's proof that a clipboard holds Halo's own dictated words (add-notes-editor design.md D8). Copy Last
/// Transcript and the copied-instead clipboard of a dictation with no text field carry `type` with `token(for:)` of
/// the copied text; a note treats a paste as the owner's own words only when that proof matches the pasted text.
/// The proof is an HMAC-SHA256 of the text's UTF-8 bytes under a 32-byte key made in memory at launch, never stored,
/// logged or written to the pasteboard. Any app that reads the pasteboard can copy a proof, but it fits only the
/// exact text Halo wrote: on other text, or after the next launch, the paste reads as from outside Halo.
public struct DictationPasteMarker: Sendable, Equatable {
    /// The private pasteboard type (HaloUI's `NotePaste.dictatedType` reads the same string).
    public static let type = NSPasteboard.PasteboardType("io.github.camkeith.halo.dictated")
    /// This launch's marker.
    public static let current = DictationPasteMarker()

    private let key: Data

    /// A new marker with a fresh random key.
    public init() {
        var generator = SystemRandomNumberGenerator()
        key = Data((0..<32).map { _ in UInt8.random(in: .min ... .max, using: &generator) })
    }

    /// The proof for `text`: 64 lowercase hex digits.
    public func token(for text: String) -> String {
        HMAC<SHA256>.authenticationCode(for: Data(text.utf8), using: SymmetricKey(data: key))
            .map { String(format: "%02x", $0) }.joined()
    }

    /// Whether `candidate`, read from `type`, is this marker's proof for `text`. The comparison takes the same time
    /// wherever the first difference is.
    public func matches(_ candidate: String, for text: String) -> Bool {
        let expected = Array(token(for: text).utf8)
        let given = Array(candidate.utf8)
        guard given.count == expected.count else { return false }
        var difference: UInt8 = 0
        for (left, right) in zip(given, expected) { difference |= left ^ right }
        return difference == 0
    }
}

// Interpolation, `String(reflecting:)` and `dump` never show the key.
extension DictationPasteMarker: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var description: String { "DictationPasteMarker(redacted)" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: [:]) }
}
