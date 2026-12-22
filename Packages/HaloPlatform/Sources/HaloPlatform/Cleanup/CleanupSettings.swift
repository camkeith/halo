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
        /// The owner's style choices per kind of writing, as JSON (add-writing-styles-and-languages D3).
        public static let kindStyles = "cleanup.kindStyles"
        /// The apps the owner moved to another kind, `[bundle id: kind]`.
        public static let appKinds = "cleanup.appKinds"
    }

    @ObservationIgnored private let defaults: UserDefaults
    /// The shipped list; `CleanupRouting.defaultRulesOnlyBundleIDs` outside tests.
    @ObservationIgnored private let defaultRulesOnly: Set<String>

    /// Clean up dictation, default on.
    public var enabled: Bool {
        didSet { defaults.set(enabled, forKey: Key.enabled) }
    }

    /// Everywhere else's preset, which the control line and the style finish use, default Standard. It keeps the key
    /// it has always had, so a style chosen before this change is still read (D3).
    public var style: CleanupStyle {
        didSet { defaults.set(style.rawValue, forKey: Key.style) }
    }

    /// What the owner chose for each kind of writing; a kind without an entry, or with a nil field, follows the
    /// default (D3). Everywhere else's preset lives in `style`.
    public private(set) var kindStyles: [WritingKind: StyleChoice] {
        didSet { write(kindStyles) }
    }

    /// The apps the owner moved, `[bundle id: kind]`. An app that sits in its own default kind keeps no row, so a
    /// later default list still reaches it.
    public private(set) var appKinds: [String: WritingKind] {
        didSet { defaults.set(appKinds.mapValues(\.rawValue), forKey: Key.appKinds) }
    }

    /// What Halo learned from the owner's edits (D8), as the store last computed it. In memory only: the library holds
    /// the evidence, so Reset Settings leaves it, as it leaves the dictionary.
    public var habits = StyleHabits.none

    /// Takes the signs of one dictation to the store; the App sets it.
    @ObservationIgnored public var onStyleSigns: (@MainActor (UUID, WritingKind, [StyleSign]) -> Void)?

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
        let stored = defaults.data(forKey: Key.kindStyles)
        kindStyles = Self.decode(stored)
        appKinds = (defaults.dictionary(forKey: Key.appKinds) as? [String: String] ?? [:])
            .compactMapValues(WritingKind.init(rawValue:))
        // The one-time carry-over (D3): an owner who had chosen Casual or Very casual keeps it in every named kind.
        // The key is written either way, so this runs once.
        if stored == nil {
            if style != .standard {
                for kind in WritingKind.learning { kindStyles[kind] = StyleChoice(preset: style) }
            }
            write(kindStyles)
        }
    }

    /// The styles as JSON under `cleanup.kindStyles`; an unreadable value reads as no choice at all.
    private func write(_ styles: [WritingKind: StyleChoice]) {
        let named = Dictionary(uniqueKeysWithValues: styles.map { ($0.key.rawValue, $0.value) })
        guard let data = try? JSONEncoder().encode(named) else { return }
        defaults.set(data, forKey: Key.kindStyles)
    }

    private static func decode(_ data: Data?) -> [WritingKind: StyleChoice] {
        guard let data, let named = try? JSONDecoder().decode([String: StyleChoice].self, from: data) else {
            return [:]
        }
        var styles: [WritingKind: StyleChoice] = [:]
        for (name, choice) in named {
            guard let kind = WritingKind(rawValue: name), !choice.isEmpty else { continue }
            styles[kind] = choice
        }
        return styles
    }

    // MARK: Writing style (add-writing-styles-and-languages D3, D4)

    /// The kind of writing an app belongs to: the owner's move, else the shipped list, else Everywhere else. Halo's
    /// own windows and an unknown app are Everywhere else.
    public func writingKind(bundleID: String?) -> WritingKind {
        guard let bundleID else { return .other }
        if let moved = appKinds[bundleID] { return moved }
        return WritingKind.defaultKind(forBundleID: bundleID) ?? .other
    }

    /// The style in use for a kind: the owner's choice, else a learned habit, else the default, field by field.
    public func writingStyle(for kind: WritingKind) -> WritingStyle {
        var choice = kindStyles[kind] ?? StyleChoice()
        if kind == .other { choice.preset = style }
        return WritingStyle.resolve(kind: kind, choice: choice, habits: habits)
    }

    /// The style in use for the app the text goes to.
    public func writingStyle(bundleID: String?) -> WritingStyle {
        writingStyle(for: writingKind(bundleID: bundleID))
    }

    /// Stores the owner's choice for a kind. Everywhere else's preset goes to `cleanup.style`, the key it has always
    /// had.
    public func choose(_ choice: StyleChoice, for kind: WritingKind) {
        var choice = choice
        if kind == .other, let preset = choice.preset {
            style = preset
            choice.preset = nil
        }
        if choice.isEmpty {
            kindStyles[kind] = nil
        } else {
            kindStyles[kind] = choice
        }
    }

    /// The owner's choice for a kind, as the sheet shows it. Everywhere else reads its preset from `style`.
    public func choice(for kind: WritingKind) -> StyleChoice {
        var choice = kindStyles[kind] ?? StyleChoice()
        if kind == .other, style != .standard { choice.preset = style }
        return choice
    }

    public func setPreset(_ preset: CleanupStyle, for kind: WritingKind) {
        var choice = choice(for: kind)
        choice.preset = preset
        choose(choice, for: kind)
    }

    public func setFinalPeriod(_ value: FinalPeriod, for kind: WritingKind) {
        var choice = choice(for: kind)
        choice.finalPeriod = value
        choose(choice, for: kind)
    }

    public func setLowercase(_ value: Bool, for kind: WritingKind) {
        var choice = choice(for: kind)
        choice.lowercase = value
        choose(choice, for: kind)
    }

    /// Moves an app to a kind. An app put back into its own default kind keeps no row of its own.
    public func move(_ bundleID: String, to kind: WritingKind) {
        if (WritingKind.defaultKind(forBundleID: bundleID) ?? .other) == kind {
            appKinds[bundleID] = nil
        } else {
            appKinds[bundleID] = kind
        }
    }

    /// Takes an app out of a kind: it goes to Everywhere else, whatever the shipped list says.
    public func removeApp(_ bundleID: String) {
        move(bundleID, to: .other)
    }

    /// The apps in a kind: the shipped list without the ones the owner moved away, plus the ones they moved in.
    public func apps(in kind: WritingKind) -> Set<String> {
        guard kind.hasApps else { return [] }
        var ids = kind.defaultBundleIDs.filter { appKinds[$0] == nil || appKinds[$0] == kind }
        for (id, moved) in appKinds where moved == kind { ids.insert(id) }
        return ids
    }

    /// The owner changed this kind's style or its app list, so Restore Defaults has an effect.
    public func isCustomized(_ kind: WritingKind) -> Bool {
        if kindStyles[kind] != nil { return true }
        // Everywhere else lists no apps, so an app taken out of another kind does not count as its change.
        guard kind.hasApps else { return style != .standard }
        return appKinds.contains { $0.value == kind || WritingKind.defaultKind(forBundleID: $0.key) == kind }
    }

    /// This kind's style and app list go back to the defaults.
    public func restoreDefaults(for kind: WritingKind) {
        kindStyles[kind] = nil
        guard kind.hasApps else {
            style = .standard
            return
        }
        appKinds = appKinds.filter { $0.value != kind && WritingKind.defaultKind(forBundleID: $0.key) != kind }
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
        kindStyles = [:]
        appKinds = [:]
        restoreDefaultRulesOnly()
    }
}
