import AppKit

/// This launch's proof that a clipboard holds Halo's own dictated words (add-notes-editor design.md D8). Copy Last
/// Transcript and the copied-instead clipboard of a dictation with no text field carry `type` with `token`; a note
/// treats a paste as the owner's own words only when the token matches. The token is 32 random bytes made in
/// memory at launch, never stored or logged, so another app cannot forge it and a previous launch's reads as
/// foreign.
public struct DictationPasteMarker: Sendable, Equatable {
    /// The private pasteboard type (HaloUI's `NotePaste.dictatedType` reads the same string).
    public static let type = NSPasteboard.PasteboardType("io.github.camkeith.halo.dictated")
    /// This launch's marker.
    public static let current = DictationPasteMarker()

    /// 64 lowercase hex digits.
    public let token: String

    /// A new marker with a fresh random token.
    public init() {
        var generator = SystemRandomNumberGenerator()
        token = (0..<32).map { _ in String(format: "%02x", UInt8.random(in: .min ... .max, using: &generator)) }
            .joined()
    }

    /// Whether `candidate`, read from `type`, is this marker's token.
    public func matches(_ candidate: String) -> Bool { candidate == token }
}

// Interpolation, `String(reflecting:)` and `dump` never show the token.
extension DictationPasteMarker: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var description: String { "DictationPasteMarker(redacted)" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: [:]) }
}
