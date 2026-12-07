import Foundation

/// Settings › Privacy › "Allow Writing Tools, Look Up, Translate and Services in Halo's
/// text" (design D19), read by every `HaloTextView` each time it is asked. Off by default.
@MainActor public final class TextServicesPolicy {
    public static let shared = TextServicesPolicy()

    public var allowed: Bool

    public init(allowed: Bool = false) {
        self.allowed = allowed
    }
}
