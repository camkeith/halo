import Foundation

/// The one text size for both editor modes (design D5, DESIGN.md): SF Pro 12 to 20 with 14
/// as the default, New York one point larger. View › Bigger, Smaller and Actual Size step
/// it; the step persists in `UserDefaults` under `notes.readingStyleStep`.
@MainActor public final class ReadingStyle {
    public static let humanSizes: [CGFloat] = [12, 13, 14, 15, 17, 20]
    public static let defaultStep = 2
    public static let defaultsKey = "notes.readingStyleStep"
    /// Posted on the main thread with the style as the object after the step changes.
    public static let didChange = Notification.Name("io.github.camkeith.halo.readingStyleDidChange")

    private let defaults: UserDefaults
    public private(set) var step: Int

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let stored = defaults.object(forKey: Self.defaultsKey) as? Int ?? Self.defaultStep
        step = min(max(stored, 0), Self.humanSizes.count - 1)
    }

    /// SF Pro body size in source mode and the Reading view.
    public var humanSize: CGFloat { Self.humanSizes[step] }
    /// New York size for machine-written text.
    public var machineSize: CGFloat { humanSize + 1 }
    /// How much larger or smaller than the default 14 pt everything is drawn.
    public var scale: CGFloat { humanSize / Self.humanSizes[Self.defaultStep] }

    public var canGrow: Bool { step < Self.humanSizes.count - 1 }
    public var canShrink: Bool { step > 0 }
    public var isDefault: Bool { step == Self.defaultStep }

    public func bigger() { set(step + 1) }
    public func smaller() { set(step - 1) }
    public func actualSize() { set(Self.defaultStep) }

    private func set(_ value: Int) {
        let clamped = min(max(value, 0), Self.humanSizes.count - 1)
        guard clamped != step else { return }
        step = clamped
        defaults.set(clamped, forKey: Self.defaultsKey)
        NotificationCenter.default.post(name: Self.didChange, object: self)
    }
}
