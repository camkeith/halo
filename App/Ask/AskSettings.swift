import Foundation
import HaloUI
import Observation
import Synchronization

/// Settings › Ask values kept in UserDefaults (add-ask D15): when Quick Ask starts a new chat and how long chats are
/// kept. The model choice lives with the language models (`LanguageModelCoordinator`), the web search provider in
/// `AskWebProviderSettings`.
@MainActor @Observable final class AskSettings {
    static let defaultIdleTimeout: AskSettingsView.IdleTimeout = .fifteenMinutes
    static let idleTimeoutKey = "ask.idleTimeoutMinutes"
    static let keepChatsKey = "ask.keepChatsDays"
    static let usesMemoryKey = "ask.usesMemory"
    static let changesLibraryKey = "ask.changesLibrary"

    @ObservationIgnored private let defaults: UserDefaults

    var idleTimeout: AskSettingsView.IdleTimeout {
        didSet { defaults.set(idleTimeout.rawValue, forKey: Self.idleTimeoutKey) }
    }

    /// Forever by default; a shorter window is written only after its confirmation (`AskRetentionModel`).
    var keepChats: AskSettingsView.KeepChats {
        didSet { defaults.set(keepChats.rawValue, forKey: Self.keepChatsKey) }
    }

    @ObservationIgnored let memory: MemorySwitch
    /// Read by `AskRunner` off the main actor.
    @ObservationIgnored let changes: ChangesSwitch

    /// Let Ask change your library (add-agent-tools D14). On by default.
    var changesLibrary: Bool {
        didSet {
            changes.isOn = changesLibrary
            defaults.set(changesLibrary, forKey: Self.changesLibraryKey)
        }
    }

    /// Use memory (add-agent-memory D7). On by default, once Memory is offered.
    var usesMemory: Bool {
        get { memory.isUsed }
        set {
            memory.isUsed = newValue
            defaults.set(newValue, forKey: Self.usesMemoryKey)
        }
    }

    init(defaults: UserDefaults, memory: MemorySwitch = MemorySwitch(), changes: ChangesSwitch = ChangesSwitch()) {
        self.defaults = defaults
        self.memory = memory
        self.changes = changes
        let changesLibrary = defaults.object(forKey: Self.changesLibraryKey) as? Bool ?? true
        self.changesLibrary = changesLibrary
        changes.isOn = changesLibrary
        memory.isUsed = defaults.object(forKey: Self.usesMemoryKey) as? Bool ?? true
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
        usesMemory = true
        changesLibrary = true
    }
}

/// Let Ask change your library, for code off the main actor.
nonisolated final class ChangesSwitch: Sendable {
    private let on = Mutex(true)

    init() {}

    var isOn: Bool {
        get { on.withLock { $0 } }
        set { on.withLock { $0 = newValue } }
    }
}
