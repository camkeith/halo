import AppKit

/// Halo's own text fields. AppKit answers an AX call aimed at its own process in process, on the calling thread, and
/// its text views trap off the main thread, so a target in Halo itself is never read or written through the AX
/// queue: its focused text view is read and written here, on the main actor.
public struct OwnWindowText: Sendable {
    /// The process whose windows these are.
    public var pid: pid_t
    /// The focused text view of the key window (a field editor while a text field edits), nil when there is none.
    public var focusedTextView: @MainActor @Sendable () -> NSTextView?

    public init(pid: pid_t, focusedTextView: @escaping @MainActor @Sendable () -> NSTextView?) {
        self.pid = pid
        self.focusedTextView = focusedTextView
    }

    /// This process and the key window's first responder.
    public static let live = OwnWindowText(pid: ProcessInfo.processInfo.processIdentifier) {
        NSApp?.keyWindow?.firstResponder as? NSTextView
    }

    /// The focused element as a target read would report it, made without an AX call. Its token is never handed to
    /// the AX client: the inserter writes Halo's own targets here (`insert`).
    @MainActor public func focus() -> FocusRead {
        guard let view = focusedTextView(), view.isEditable else { return .noFocusedElement }
        // A window's text fields share one field editor, so a field is told apart by the field it edits.
        let identity: AnyObject = (view.isFieldEditor ? view.delegate as AnyObject? : nil) ?? view
        let token = ElementToken(
            rawValue: Self.ownTokenBit | UInt64(UInt(bitPattern: ObjectIdentifier(identity).hashValue)))
        return .focused(
            FocusedElement(
                token: token, window: nil, role: view.isFieldEditor ? "AXTextField" : "AXTextArea",
                subrole: Self.isSecure(view) ? "AXSecureTextField" : nil, selectedTextSettable: true,
                hasWebAreaAncestor: false))
    }

    /// What `insert` did.
    public enum Insertion: Sendable, Equatable {
        case inserted, unchanged, noTextField, secureField
    }

    /// Inserts `text` at the focused text view's selection, as typing would (undo and the field's delegate included).
    @MainActor public func insert(_ text: String) -> Insertion {
        guard let view = focusedTextView(), view.isEditable else { return .noTextField }
        guard !Self.isSecure(view) else { return .secureField }
        let before = view.string
        let selection = view.selectedRange()
        view.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
        if view.string != before { return .inserted }
        // Words that replace an identical selection leave the string as it was; the caret then sits after them.
        let replacedIdentical =
            selection.length > 0 && (before as NSString).substring(with: selection) == text
            && view.selectedRange() == NSRange(location: selection.upperBound, length: 0)
        return replacedIdentical ? .inserted : .unchanged
    }

    /// The live client mints tokens counting up from 1, so it never reaches this bit.
    static let ownTokenBit: UInt64 = 1 << 63

    /// A password field's field editor edits an `NSSecureTextField`.
    @MainActor static func isSecure(_ view: NSTextView) -> Bool {
        view.isFieldEditor && view.delegate is NSSecureTextField
    }
}
