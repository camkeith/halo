/// Splits text for the typing route (add-dictation design.md D8 "Typing"): chunks of at most
/// 20 UTF-16 units, each posted as one key event's Unicode string, with a surrogate pair never
/// split across two chunks. Used only when the layout has no Command-V key.
public enum UnicodeTyper {
    public static let chunkLength = 20

    /// Pure: the UTF-16 chunks of `text`, in order.
    public static func chunks(_ text: String, length: Int = chunkLength) -> [[UInt16]] {
        var chunks: [[UInt16]] = []
        var current: [UInt16] = []
        for scalar in text.unicodeScalars {
            let units = Array(String(scalar).utf16)
            if current.count + units.count > length {
                chunks.append(current)
                current = []
            }
            current += units
        }
        if !current.isEmpty { chunks.append(current) }
        return chunks
    }
}
