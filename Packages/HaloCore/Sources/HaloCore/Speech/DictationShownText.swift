/// The text shown and copied from a kept dictation.
public enum DictationShownText {
    public static func select(raw: String, cleaned: String, corrected: String?, aiEditUndone: Bool) -> String {
        if let corrected { return nonblank(corrected) ?? "" }
        if !aiEditUndone, let cleaned = nonblank(cleaned) { return cleaned }
        return nonblank(raw) ?? ""
    }

    /// Match the library's SQL whitespace set and preserve the original bytes of a nonblank transcript.
    public static func nonblank(_ text: String) -> String? {
        let hasText = text.utf8.contains { byte in
            switch byte {
            case 9, 10, 13, 32: false
            default: true
            }
        }
        return hasText ? text : nil
    }
}
