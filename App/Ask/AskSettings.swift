import Foundation
import HaloUI
import Observation

/// Settings › Ask values kept in UserDefaults (add-ask D15): when Quick Ask starts a new chat and how long chats are
/// kept. The model choice lives with the language models (`LanguageModelCoordinator`), the web search provider in
/// `AskWebProviderSettings`.
@MainActor @Observable final class AskSettings {
    static let defaultIdleTimeout: AskSettingsView.IdleTimeout = .fifteenMinutes
    static let idleTimeoutKey = "ask.idleTimeoutMinutes"
    static let keepChatsKey = "ask.keepChatsDays"

    @ObservationIgnored private let defaults: UserDefaults

    var idleTimeout: AskSettingsView.IdleTimeout {
        didSet { defaults.set(idleTimeout.rawValue, forKey: Self.idleTimeoutKey) }
    }

    /// Forever by default; a shorter window is written only after its confirmation (`AskRetentionModel`).
    var keepChats: AskSettingsView.KeepChats {
        didSet { defaults.set(keepChats.rawValue, forKey: Self.keepChatsKey) }
    }

    init(defaults: UserDefaults) {
        self.defaults = defaults
        idleTimeout =
            (defaults.object(forKey: Self.idleTimeoutKey) as? Int)
            .flatMap(AskSettingsView.IdleTimeout.init(rawValue:)) ?? Self.defaultIdleTimeout
        keepChats =
            (defaults.object(forKey: Self.keepChatsKey) as? Int)
            .flatMap(AskSettingsView.KeepChats.init(rawValue:)) ?? .forever
    }

    /// Settings › Reset Settings.
    func reset() {
        idleTimeout = Self.defaultIdleTimeout
        keepChats = .forever
    }
}
