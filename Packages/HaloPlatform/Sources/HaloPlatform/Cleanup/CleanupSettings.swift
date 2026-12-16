import Foundation
import HaloCore
import Observation

/// The stored cleanup settings (add-dictation-cleanup D10) over an injected `UserDefaults`, the `DictationSettings`
/// pattern: each value is read once at init and written on every change; a missing or unknown value reads as the
/// default. The rules-only list is stored as the user's additions and removals against the default list, so a later
/// default reaches users who changed the list, except for apps they removed.
@MainActor @Observable public final class CleanupSettings {
    /// The defaults keys (D10).
    public enum Key {
        public static let enabled = "cleanup.enabled"
        public static let style = "cleanup.style"
        public static let lists = "cleanup.lists"
        public static let matchContext = "cleanup.matchContext"
        public static let rulesOnlyAdded = "cleanup.rulesOnlyAdded"
        public static let rulesOnlyRemoved = "cleanup.rulesOnlyRemoved"
    }

    @ObservationIgnored private let defaults: UserDefaults
    /// The shipped list; `CleanupRouting.defaultRulesOnlyBundleIDs` outside tests.
    @ObservationIgnored private let defaultRulesOnly: Set<String>

    /// Clean up dictation, default on.
    public var enabled: Bool {
        didSet { defaults.set(enabled, forKey: Key.enabled) }
    }

    /// The style the control line and the style finish use, default Standard.
    public var style: CleanupStyle {
        didSet { defaults.set(style.rawValue, forKey: Key.style) }
    }

    /// Format lists, default on.
    public var lists: Bool {
        didSet { defaults.set(lists, forKey: Key.lists) }
    }

    /// Match the text around the cursor (the one caret context read, D5), default on.
    public var matchContext: Bool {
        didSet { defaults.set(matchContext, forKey: Key.matchContext) }
    }

    /// Apps the user added that are not in the default list.
    public private(set) var rulesOnlyAdded: Set<String> {
        didSet { defaults.set(rulesOnlyAdded.sorted(), forKey: Key.rulesOnlyAdded) }
    }

    /// Default apps the user removed. Never holds a terminal.
    public private(set) var rulesOnlyRemoved: Set<String> {
        didSet { defaults.set(rulesOnlyRemoved.sorted(), forKey: Key.rulesOnlyRemoved) }
    }

    /// The apps that get rules only: the default list plus the user's additions minus their removals.
    public var effectiveRulesOnly: Set<String> {
        defaultRulesOnly.union(rulesOnlyAdded).subtracting(rulesOnlyRemoved)
    }

    public init(defaults: UserDefaults, defaultRulesOnly: Set<String> = CleanupRouting.defaultRulesOnlyBundleIDs) {
        self.defaults = defaults
        self.defaultRulesOnly = defaultRulesOnly
        enabled = defaults.object(forKey: Key.enabled) as? Bool ?? true
        style = defaults.string(forKey: Key.style).flatMap(CleanupStyle.init(rawValue:)) ?? .standard
        lists = defaults.object(forKey: Key.lists) as? Bool ?? true
        matchContext = defaults.object(forKey: Key.matchContext) as? Bool ?? true
        rulesOnlyAdded = Set(defaults.stringArray(forKey: Key.rulesOnlyAdded) ?? [])
        rulesOnlyRemoved = Set(defaults.stringArray(forKey: Key.rulesOnlyRemoved) ?? [])
            .subtracting(CleanupRouting.terminalBundleIDs)
    }

    /// Puts an app in the rules-only list.
    public func add(_ bundleID: String) {
        if rulesOnlyRemoved.contains(bundleID) { rulesOnlyRemoved.remove(bundleID) }
        if !defaultRulesOnly.contains(bundleID), !rulesOnlyAdded.contains(bundleID) { rulesOnlyAdded.insert(bundleID) }
    }

    /// Takes an app out of the rules-only list. A terminal always stays, so removing one changes nothing.
    public func remove(_ bundleID: String) {
        guard !CleanupRouting.terminalBundleIDs.contains(bundleID) else { return }
        if rulesOnlyAdded.contains(bundleID) { rulesOnlyAdded.remove(bundleID) }
        if defaultRulesOnly.contains(bundleID), !rulesOnlyRemoved.contains(bundleID) {
            rulesOnlyRemoved.insert(bundleID)
        }
    }

    /// The rules-only list goes back to the default list.
    public func restoreDefaultRulesOnly() {
        rulesOnlyAdded = []
        rulesOnlyRemoved = []
    }

    /// Puts every cleanup value and the rules-only list back to their defaults (Reset Settings).
    public func resetCleanup() {
        enabled = true
        style = .standard
        lists = true
        matchContext = true
        restoreDefaultRulesOnly()
    }
}
