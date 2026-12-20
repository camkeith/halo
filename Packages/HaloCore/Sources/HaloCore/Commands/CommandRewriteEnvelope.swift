/// Reads the one `<rewrite>` envelope of a reply, while it streams and when it is complete (add-voice-commands D8).
/// What a model writes before the envelope, such as its reasoning, is left out and never shown; a reply with no
/// envelope at all is taken whole once it is complete, and never shown while it streams (build note 55).
public struct CommandRewriteEnvelope {
    private static let opening = Array("<rewrite>".utf8)
    private static let closing = Array("</rewrite>".utf8)
    private static let envelopeAllowance = opening.count + closing.count + 64
    private let maximumBytes: Int
    private var frame: [UInt8] = []
    private var payload: [UInt8] = []
    /// The bytes before the opening tag, kept until it comes.
    private var leading: [UInt8] = []
    private var isOpen = false
    private var candidate: [UInt8] = []
    private var closed = false
    /// The opening tag was the prompt's (`CommandPrompt.replyStart`), so the reply starts inside the envelope.
    private let prefilled: Bool
    /// A prefilled reply wrote the opening tag once more before its text, which is ignored.
    private var repeatedOpening = false
    public private(set) var failure: CommandGuard.Rejection?

    /// `prefilled` reads a reply to `CommandPrompt.request`, which starts the reply with the opening tag.
    public init(maximumBytes: Int, prefilled: Bool = false) {
        self.maximumBytes = maximumBytes
        self.prefilled = prefilled
        isOpen = prefilled
    }

    /// Whether the text has an envelope; a reply without one is taken whole and pointed out (`.unmarked`).
    var isMarked: Bool { closed }

    /// The text outside `<think>` blocks, or nil while one is still open.
    private static func outsideReasoning(_ text: String) -> String? {
        let visible = InvisibleText.visible(text)
        var outside = ""
        var rest = Substring(visible)
        while let start = rest.range(of: "<think>", options: .caseInsensitive) {
            outside += rest[..<start.lowerBound]
            guard let end = rest[start.upperBound...].range(of: "</think>", options: .caseInsensitive) else {
                return nil
            }
            rest = rest[end.upperBound...]
        }
        return outside + rest
    }

    /// Partial payload only. This is never an actionable result.
    public var preview: String? {
        let text = InvisibleText.visible(String(decoding: payload, as: UTF8.self))
        let visible = closed ? text : CommandGuard.visibleRewritePrefix(text)
        return visible.isEmpty ? nil : visible
    }

    /// The text in the envelope, or a whole reply that has no envelope at all (build note 55); nil for an envelope
    /// that was opened and not closed, or a closing tag without an opening one.
    var completedPayload: [UInt8]? {
        guard failure == nil else { return nil }
        if closed { return payload }
        // A prefilled reply that the model ended without the closing tag: its text, unless it stopped inside a tag.
        if prefilled {
            return candidate.count > 1 && Self.closing.starts(with: candidate) ? nil : payload + candidate
        }
        guard !isOpen, !String(decoding: leading, as: UTF8.self).localizedCaseInsensitiveContains("</rewrite") else {
            return nil
        }
        return leading
    }

    public mutating func append(_ chunk: String) {
        guard failure == nil else { return }
        let count = chunk.utf8.count
        guard frame.count + count - Self.envelopeAllowance <= maximumBytes else {
            fail(.outputLimit)
            return
        }
        guard !chunk.unicodeScalars.contains(where: CommandGuard.disallowsControl) else {
            fail(.unsafePayload)
            return
        }
        frame.append(contentsOf: chunk.utf8)
        for byte in chunk.utf8 {
            if closed {
                if !Self.isOuterSpace(byte) { fail(.malformedFrame) }
            } else if !isOpen {
                leading.append(byte)
                if leading.count >= Self.opening.count, leading.suffix(Self.opening.count).elementsEqual(Self.opening) {
                    // An opening quoted in unfinished reasoning opens nothing; a closing tag outside the reasoning
                    // before the opening one is a broken frame.
                    let before = Self.outsideReasoning(
                        String(decoding: leading.dropLast(Self.opening.count), as: UTF8.self))
                    if let before {
                        if before.localizedCaseInsensitiveContains("</rewrite") {
                            fail(.malformedFrame)
                        } else {
                            isOpen = true
                            leading = []
                        }
                    }
                }
            } else {
                appendPayloadByte(byte)
            }
            if failure != nil { return }
        }
        // A hidden character between `<` and a name must not hide a mark.
        let text = InvisibleText.visible(String(decoding: payload, as: UTF8.self))
        if CommandGuard.containsProtocolMarker(closed ? text : CommandGuard.visibleRewritePrefix(text)) {
            fail(.unsafePayload)
        }
    }

    private mutating func appendPayloadByte(_ byte: UInt8) {
        // Withhold possible delimiter bytes until they can be classified.
        if candidate.isEmpty, byte != Self.opening[0] {
            payload.append(byte)
        } else {
            candidate.append(byte)
            if candidate == Self.closing {
                closed = true
            } else if candidate == Self.opening {
                if prefilled, !repeatedOpening, payload.allSatisfy(Self.isOuterSpace) {
                    // The model wrote the prefilled tag again before its text.
                    repeatedOpening = true
                    payload = []
                    candidate = []
                } else {
                    fail(.malformedFrame)
                }
            } else if !Self.closing.starts(with: candidate), !Self.opening.starts(with: candidate) {
                // A new '<' could be the start of the next candidate.
                if byte == Self.opening[0] {
                    payload.append(contentsOf: candidate.dropLast())
                    candidate = [byte]
                } else {
                    payload.append(contentsOf: candidate)
                    candidate.removeAll(keepingCapacity: true)
                }
            }
        }
        if payload.count > maximumBytes { fail(.outputLimit) }
    }

    private mutating func fail(_ reason: CommandGuard.Rejection) {
        failure = reason
        frame = []
        payload = []
        leading = []
        candidate = []
    }

    private static func isOuterSpace(_ byte: UInt8) -> Bool { byte == 32 || byte == 9 || byte == 10 || byte == 13 }
}
