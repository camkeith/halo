/// The characters around the caret from the one context read at the start of a dictation (add-dictation-cleanup D5):
/// at most 16 UTF-16 units before and 8 after. It lives in the session's memory only; it is never logged, stored or
/// sent over XPC.
public struct CaretContext: Sendable, Equatable {
    public var before: String
    public var after: String
    /// Identifies the element that was read, so a context from another element is discarded at insertion.
    public var elementToken: String

    public init(before: String, after: String, elementToken: String) {
        self.before = before
        self.after = after
        self.elementToken = elementToken
    }
}
