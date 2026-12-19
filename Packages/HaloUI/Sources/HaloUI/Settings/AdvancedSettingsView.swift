import SwiftUI

/// What the Advanced pane shows besides its fixed rows: the fineness line switch (add-dictation-history D6) and Copy
/// Report's confirmation.
public struct AdvancedSettingsViewState: Sendable, Equatable {
    public var showFineness: Bool
    /// Copy Report just put the report on the clipboard; the button reads "Copied" for
    /// `DiagnosticsViewState.copiedDuration`, as in Diagnostics.
    public var reportCopied: Bool

    public init(showFineness: Bool = true, reportCopied: Bool = false) {
        self.showFineness = showFineness
        self.reportCopied = reportCopied
    }

    public var copyReportTitle: String { reportCopied ? DiagnosticsViewState.copiedTitle : "Copy Report" }
}

/// Advanced: Diagnostics, Copy Report, what the logs contain, the fineness line, and reset of the settings that exist.
public struct AdvancedSettingsView: View {
    public static let diagnosticsTitle = "Diagnostics"
    public static let openDiagnosticsTitle = "Open Diagnostics"
    public static let logs =
        "Halo's logs stay on this Mac. They never contain what you said, what you wrote, or your clipboard."
    public static let dictationsTitle = "Dictations"
    public static let finenessTitle = "Show how much Halo changed"
    public static let finenessLine = "Shows \"96% your words, 4% cleaned up\" under each dictation."
    /// The same action as Privacy's, with the same name and question.
    public static let resetTitle = PrivacySettingsViewState.resetSettingsTitle
    public static let resetConfirm = PrivacySettingsViewState.resetSettingsConfirm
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
                Button(state.copyReportTitle) { actions.copyReport() }
            } header: {
                Text(Self.diagnosticsTitle)
            }
            Section {
                Toggle(isOn: binding(state.showFineness, actions.setShowFineness)) {
                    Text(Self.finenessTitle)
                    Text(Self.finenessLine).foregroundStyle(HaloTokens.Color.ink2.color)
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
        // Halo's own sheet, not the system dialog: its destructive button measured below 4.5:1 (#119).
        .sheet(isPresented: $confirmReset) {
            HaloDestructiveConfirmation(
                title: Self.resetTitle, message: Self.resetConfirm, confirmTitle: Self.resetTitle,
                cancel: { confirmReset = false },
                confirm: {
                    actions.resetSettings()
                    confirmReset = false
                })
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
