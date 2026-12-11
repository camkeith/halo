import AppKit

/// What one plain-text read of the general pasteboard found (add-personalization D13, D14).
public enum PasteboardText: Sendable, Equatable {
    case text(String)
    /// The item is marked concealed or transient (a password manager's secret): never read.
    case concealed
    case empty

    public var string: String? {
        if case .text(let text) = self { text } else { nil }
    }
}

/// One explicit read of the general pasteboard's plain text, for Teach Halo's fallback and a snippet's
/// `{clipboard}`; tests pass fakes. An item marked `org.nspasteboard.ConcealedType` or `TransientType` is not read.
public struct PasteboardReading: Sendable {
    public var read: @MainActor () -> PasteboardText

    public init(read: @escaping @MainActor () -> PasteboardText) {
        self.read = read
    }

    public static let live = PasteboardReading {
        let pasteboard = NSPasteboard.general
        return classify(types: pasteboard.types ?? []) { pasteboard.string(forType: .string) }
    }

    /// Concealed or transient items are reported without reading their string; otherwise the string is read once.
    @MainActor static func classify(types: [NSPasteboard.PasteboardType], string: () -> String?) -> PasteboardText {
        if types.contains(PasteboardWriter.concealedType) || types.contains(PasteboardWriter.transientType) {
            return .concealed
        }
        guard let text = string(), !text.isEmpty else { return .empty }
        return .text(text)
    }
}
