import Foundation
import Observation

/// Settings › General › Write short titles (add-notes-ai D19), on until the person turns it off.
@MainActor @Observable final class TitleSettings {
    static let key = "titles.write"

    private(set) var writesTitles: Bool
    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults) {
        self.defaults = defaults
        writesTitles = defaults.object(forKey: Self.key) as? Bool ?? true
    }

    func set(_ on: Bool) {
        writesTitles = on
        defaults.set(on, forKey: Self.key)
    }
}
