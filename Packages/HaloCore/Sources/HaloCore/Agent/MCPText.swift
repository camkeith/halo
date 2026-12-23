import Foundation

/// Text that a server wrote, measured in UTF-8 bytes. One Swift `Character` can hold thousands of combining marks, so a
/// limit in characters is no limit for text that somebody else chose.
enum MCPText {
    /// What it costs in a prompt: Ask's estimate, over bytes. The same for English, and higher for other scripts, whose
    /// characters take more tokens too.
    static func tokens(_ text: String) -> Int {
        Int((Double(text.utf8.count) / AskPrompt.charactersPerToken).rounded(.up))
    }

    /// The beginning of `text` in at most `bytes`, without half a scalar at its end.
    static func cut(_ text: String, bytes: Int) -> String {
        guard text.utf8.count > bytes else { return text }
        var end = text.utf8.index(text.startIndex, offsetBy: max(0, bytes))
        while end.samePosition(in: text.unicodeScalars) == nil { end = text.utf8.index(before: end) }
        return String(text.unicodeScalars[..<end])
    }
}
