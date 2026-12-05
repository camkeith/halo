import SwiftUI

/// Advanced: Diagnostics, Copy Report, what the logs contain, and reset of the settings that exist.
public struct AdvancedSettingsView: View {
    public static let diagnosticsTitle = "Diagnostics"
    public static let openDiagnosticsTitle = "Open Diagnostics"
    public static let copyReportTitle = "Copy Report"
    public static let logs =
        "Halo's logs stay on this Mac. They never contain what you said, what you wrote, or your clipboard."
    public static let resetTitle = "Reset All Settings"
    public static let resetConfirm =
        "Reset dictation and the speech engine choice to their defaults? Downloaded models stay."

    private let actions: AdvancedSettingsActions
    @State private var confirmReset = false

    public init(actions: AdvancedSettingsActions) {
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

    public init(
        showDiagnostics: @escaping @MainActor @Sendable () -> Void = {},
        copyReport: @escaping @MainActor @Sendable () -> Void = {},
        resetSettings: @escaping @MainActor @Sendable () -> Void = {}
    ) {
        self.showDiagnostics = showDiagnostics
        self.copyReport = copyReport
        self.resetSettings = resetSettings
    }
}
