import SwiftUI

/// What the Advanced pane shows besides its fixed rows: the fineness line switch (add-dictation-history D6).
public struct AdvancedSettingsViewState: Sendable, Equatable {
    public var showFineness: Bool

    public init(showFineness: Bool = true) {
        self.showFineness = showFineness
    }
}

/// Advanced: Diagnostics, Copy Report, what the logs contain, the fineness line, and reset of the settings that exist.
public struct AdvancedSettingsView: View {
    public static let diagnosticsTitle = "Diagnostics"
    public static let openDiagnosticsTitle = "Open Diagnostics"
    public static let copyReportTitle = "Copy Report"
    public static let logs =
        "Halo's logs stay on this Mac. They never contain what you said, what you wrote, or your clipboard."
    public static let dictationsTitle = "Dictations"
    public static let finenessTitle = "Show how much Halo changed"
    public static let finenessLine = "Shows \"96% your words, 4% cleaned up\" under each dictation."
    public static let resetTitle = "Reset All Settings"
    public static let resetConfirm =
        "Reset dictation, dictation history and the speech engine choice to their defaults? Downloaded models "
        + "stay, and Halo asks before deleting any dictation."

    private let state: AdvancedSettingsViewState
    private let actions: AdvancedSettingsActions
    @State private var confirmReset = false

    public init(state: AdvancedSettingsViewState = AdvancedSettingsViewState(), actions: AdvancedSettingsActions) {
        self.state = state
        self.actions = actions
    }

    public var body: some View {
        SettingsPane {
            Section {
                Button(Self.openDiagnosticsTitle) { actions.showDiagnostics() }
                Button(Self.copyReportTitle) { actions.copyReport() }
            } header: {
                Text(Self.diagnosticsTitle)
            }
            Section {
                Toggle(isOn: binding(state.showFineness, actions.setShowFineness)) {
                    Text(Self.finenessTitle)
                    Text(Self.finenessLine)
                }
            } header: {
                Text(Self.dictationsTitle)
            }
            Section {
                SettingsLine(text: Self.logs)
            } header: {
                Text("Logs")
            }
            Section {
                Button(Self.resetTitle, role: .destructive) { confirmReset = true }
            }
        }
        .confirmationDialog(Self.resetTitle, isPresented: $confirmReset, titleVisibility: .visible) {
            Button(Self.resetTitle, role: .destructive) { actions.resetSettings() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(Self.resetConfirm)
        }
    }
}

public struct AdvancedSettingsActions: Sendable {
    public var showDiagnostics: @MainActor @Sendable () -> Void
    public var copyReport: @MainActor @Sendable () -> Void
    public var resetSettings: @MainActor @Sendable () -> Void
    public var setShowFineness: @MainActor @Sendable (Bool) -> Void

    public init(
        showDiagnostics: @escaping @MainActor @Sendable () -> Void = {},
        copyReport: @escaping @MainActor @Sendable () -> Void = {},
        resetSettings: @escaping @MainActor @Sendable () -> Void = {},
        setShowFineness: @escaping @MainActor @Sendable (Bool) -> Void = { _ in }
    ) {
        self.showDiagnostics = showDiagnostics
        self.copyReport = copyReport
        self.resetSettings = resetSettings
        self.setShowFineness = setShowFineness
    }
}
