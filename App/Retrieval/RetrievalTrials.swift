import Foundation

/// Retrieval rules that are built and off, because each changes what a language model answers from and has not been
/// scored yet (add-context-retrieval, Lead decisions 2026-12-21, O5). The change that scores one deletes its switch.
nonisolated struct RetrievalTrials: Equatable, Sendable {
    /// Weigh each word by how rare it is in the chosen folder or time, not in the whole library.
    var scopedStatistics = false
    /// Write a passage's whole date into the prompt: "Thursday, December 10, 2026" for "Thu".
    var fullDates = false
    /// When no word matches at any date, show the newest of the asked time and say that nothing matched.
    var newestWhenUnmatched = false

    private static let names: [(name: String, rule: WritableKeyPath<Self, Bool> & Sendable)] = [
        ("scopedStatistics", \.scopedStatistics), ("fullDates", \.fullDates),
        ("newestWhenUnmatched", \.newestWhenUnmatched),
    ]

    /// Nil for a name that no rule has, so a typing mistake cannot pass for a measurement.
    init?(names: [String]) {
        for name in names {
            guard let rule = Self.names.first(where: { $0.name == name })?.rule else { return nil }
            self[keyPath: rule] = true
        }
    }

    init() {}

    /// `defaults write <bundle id> retrieval.fullDates -bool YES`. Only the app reads this, never a package or a test.
    init(defaults: UserDefaults) {
        for (name, rule) in Self.names { self[keyPath: rule] = defaults.bool(forKey: "retrieval.\(name)") }
    }
}
