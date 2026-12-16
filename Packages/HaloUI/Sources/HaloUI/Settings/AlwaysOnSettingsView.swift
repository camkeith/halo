import SwiftUI

/// What the Always-on Settings pane shows: rolling audio retention. This build does not record in the background,
/// so the pane says the choice applies when a later version adds Always-on (update-legal-terms, audit round 6).
public struct AlwaysOnSettingsViewState: Sendable, Equatable {
    public var audioRetention: String

    public static let title = "Audio retention"
    public static let pickerTitle = "Keep audio for"
    public static let footer =
        "Halo deletes Always-on audio after this window."
    public static let note =
        "This build does not record in the background. This choice applies when a later version adds Always-on."

    public static let retentionOptions: [(id: String, title: String)] = [
        ("oneHour", "1 hour"),
        ("sixHours", "6 hours"),
        ("oneDay", "24 hours"),
        ("threeDays", "3 days"),
        ("sevenDays", "7 days"),
    ]

    public init(audioRetention: String) {
        self.audioRetention = audioRetention
    }
}

public struct AlwaysOnSettingsActions: Sendable {
    public var setAudioRetention: @MainActor @Sendable (String) -> Void

    public init(setAudioRetention: @escaping @MainActor @Sendable (String) -> Void = { _ in }) {
        self.setAudioRetention = setAudioRetention
    }
}

/// The Always-on Settings pane: the rolling audio window.
public struct AlwaysOnSettingsView: View {
    private typealias S = AlwaysOnSettingsViewState

    private let state: AlwaysOnSettingsViewState
    private let actions: AlwaysOnSettingsActions

    public init(state: AlwaysOnSettingsViewState, actions: AlwaysOnSettingsActions) {
        self.state = state
        self.actions = actions
    }

    public var body: some View {
        SettingsPane {
            Section {
                Picker(S.pickerTitle, selection: binding(state.audioRetention, actions.setAudioRetention)) {
                    ForEach(S.retentionOptions, id: \.id) { option in
                        Text(option.title).tag(option.id)
                    }
                }
            } header: {
                Text(S.title)
            } footer: {
                SettingsLine(text: S.footer)
            }
            Section {
                SettingsLine(text: S.note)
            }
        }
    }
}
