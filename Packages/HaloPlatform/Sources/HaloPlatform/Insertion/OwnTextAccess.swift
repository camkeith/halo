import AppKit

/// The focused text view in one of Halo's own windows, as `OwnTextAccess` reports it.
public struct OwnTextField: Sendable, Equatable {
    /// The view the words go into: the text field for a field editor, else the text view.
    public var id: ObjectIdentifier
    public var window: ObjectIdentifier?
    /// `AXTextField` for a field editor, `AXTextArea` for a text view.
    public var role: String
    /// The field is an `NSSecureTextField`.
    public var isSecure: Bool

    public init(id: ObjectIdentifier, window: ObjectIdentifier?, role: String, isSecure: Bool) {
        self.id = id
        self.window = window
        self.role = role
        self.isSecure = isSecure
    }
}

/// Reads and writes Halo's own focused text view on the main actor. An AX call to Halo's own pid runs in process on
/// the calling thread, so an AX write from the AX queue made AppKit edit an `NSTextView` off the main thread and
/// crashed Halo (a libdispatch queue assertion). `LiveAccessibilityClient` sends every call about Halo's own windows
/// here instead, and makes no AX call for them.
public protocol OwnTextAccess: Sendable {
    /// The key window's editable text view, nil when the first responder is not one.
    @MainActor func focusedField() -> OwnTextField?
    /// Inserts `text` over the selection of the field with this id; false when it no longer has focus or is not
    /// editable.
    @MainActor func insert(_ text: String, into id: ObjectIdentifier) -> Bool
    /// The value and caret of the field with this id, nil when it no longer has focus.
    @MainActor func state(of id: ObjectIdentifier) -> TextState?
}

/// The live access over the key window's first responder.
public struct AppKitOwnText: OwnTextAccess {
    private let responder: @MainActor @Sendable () -> NSResponder?

    /// - Parameter responder: the first responder to use; by default the key window's.
    public init(responder: @escaping @MainActor @Sendable () -> NSResponder? = { NSApp?.keyWindow?.firstResponder }) {
        self.responder = responder
    }

    public func focusedField() -> OwnTextField? {
        guard let (view, field) = focused() else { return nil }
        let role = field == nil ? "AXTextArea" : "AXTextField"
        return OwnTextField(
            id: ObjectIdentifier(field ?? view), window: view.window.map(ObjectIdentifier.init), role: role,
            isSecure: field is NSSecureTextField)
    }

    public func insert(_ text: String, into id: ObjectIdentifier) -> Bool {
        guard let view = view(id) else { return false }
        view.insertText(text, replacementRange: view.selectedRange())
        return true
    }

    public func state(of id: ObjectIdentifier) -> TextState? {
        guard let view = view(id) else { return nil }
        return TextState(value: view.string, caret: view.selectedRange().upperBound)
    }

    /// The focused editable text view and, for a field editor, its text field.
    @MainActor private func focused() -> (NSTextView, NSTextField?)? {
        guard let view = responder() as? NSTextView, view.isEditable else { return nil }
        return (view, view.isFieldEditor ? view.delegate as? NSTextField : nil)
    }

    @MainActor private func view(_ id: ObjectIdentifier) -> NSTextView? {
        guard let (view, field) = focused(), ObjectIdentifier(field ?? view) == id else { return nil }
        return view
    }
}
