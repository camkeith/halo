/// Reads the one `<rewrite>` envelope of a reply, while it streams and when it is complete (add-voice-commands D8).
/// What a model writes before the envelope, such as its reasoning, is left out and never shown (build note 55).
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
    public private(set) var failure: CommandGuard.Rejection?

    public init(maximumBytes: Int) { self.maximumBytes = maximumBytes }

    /// Partial payload only. This is never an actionable result.
    public var preview: String? {
        let text = InvisibleText.visible(String(decoding: payload, as: UTF8.self))
        let visible = closed ? text : CommandGuard.visibleRewritePrefix(text)
        return visible.isEmpty ? nil : visible
    }

    var completedPayload: [UInt8]? { closed && failure == nil ? payload : nil }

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
                    isOpen = true
                    leading = []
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
                fail(.malformedFrame)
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
