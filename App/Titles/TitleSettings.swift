import Foundation
import Observation

/// Settings › General › Write short titles (add-notes-ai D19), off until the person turns it on.
@MainActor @Observable final class TitleSettings {
    static let key = "titles.write"
    /// Off until title quality is measured (add-item-titles, lead decision 4). The legal texts and the documents say
    /// so too: change them together.
    static let standard = false

    private(set) var writesTitles: Bool
    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults) {
        self.defaults = defaults
        writesTitles = defaults.object(forKey: Self.key) as? Bool ?? Self.standard
    }

    func set(_ on: Bool) {
        writesTitles = on
        defaults.set(on, forKey: Self.key)
    }

    /// Settings › Reset Settings.
    func reset() {
        writesTitles = Self.standard
        defaults.removeObject(forKey: Self.key)
    }
}
