import SwiftUI

/// The Privacy pane: everything stays on this Mac, the permissions Halo asks for today, the one way data leaves
/// (model downloads), and delete controls for data that exists.
public struct PrivacySettingsViewState: Sendable, Equatable {
    public struct Permission: Sendable, Equatable, Identifiable {
        public var id: String
        public var name: String
        public var words: String
        public var status: HealthStatus
        public var actionTitle: String

        public init(id: String, name: String, words: String, status: HealthStatus, actionTitle: String) {
            self.id = id
            self.name = name
            self.words = words
            self.status = status
            self.actionTitle = actionTitle
        }
    }

    public var permissions: [Permission]
    public var hotkeyLine: String?

    public static let statement = "Everything stays on this Mac."
    public static let statementDetail =
        "Halo has no account and no telemetry. Recordings, transcripts and settings stay on this Mac."
    public static let permissionsTitle = "Permissions"
    public static let leavesTitle = "Leaves this Mac"
    public static let leavesDetail =
        "Model downloads. Halo downloads speech and cleanup models from huggingface.co when you choose Download or Re-download."
    public static let dataTitle = "On this Mac"
    public static let deleteModelsTitle = "Delete Downloaded Models"
    public static let deleteModelsConfirm =
        "Delete every model Halo has downloaded? Dictation needs Parakeet Ultra, and you can download the models again later."
    public static let resetSettingsTitle = "Reset Settings"
    public static let resetSettingsConfirm =
        "Reset dictation and the speech engine choice to their defaults? Downloaded models stay."
    public static let policyTitle = "Privacy Policy"
    public static let termsTitle = "Terms of Service"

    public init(permissions: [Permission], hotkeyLine: String?) {
        self.permissions = permissions
        self.hotkeyLine = hotkeyLine
    }

    public static func make(_ input: PrivacySettingsInput) -> PrivacySettingsViewState {
        PrivacySettingsViewState(
            permissions: [
                Permission(
                    id: "microphone", name: "Microphone", words: input.microphoneWords,
                    status: input.microphoneStatus, actionTitle: "Open Microphone Settings"),
                Permission(
                    id: "typing", name: input.typingName, words: input.typingWords, status: input.typingStatus,
                    actionTitle: "Open \(input.typingName) Settings"),
                Permission(
                    id: "inputMonitoring", name: "Input Monitoring", words: input.inputMonitoringWords,
                    status: input.inputMonitoringStatus, actionTitle: "Open Input Monitoring Settings"),
            ],
            hotkeyLine: input.hotkeyLine
        )
    }
}

/// Permission words the App maps from a health report. Meeting audio is absent until that feature exists.
public struct PrivacySettingsInput: Sendable, Equatable {
    public var microphoneWords: String
    public var microphoneStatus: HealthStatus
    public var typingName: String
    public var typingWords: String
    public var typingStatus: HealthStatus
    public var inputMonitoringWords: String
    public var inputMonitoringStatus: HealthStatus
    public var hotkeyLine: String?

    public init(
        microphoneWords: String, microphoneStatus: HealthStatus, typingName: String, typingWords: String,
        typingStatus: HealthStatus, inputMonitoringWords: String, inputMonitoringStatus: HealthStatus,
        hotkeyLine: String?
    ) {
        self.microphoneWords = microphoneWords
        self.microphoneStatus = microphoneStatus
        self.typingName = typingName
        self.typingWords = typingWords
        self.typingStatus = typingStatus
        self.inputMonitoringWords = inputMonitoringWords
        self.inputMonitoringStatus = inputMonitoringStatus
        self.hotkeyLine = hotkeyLine
    }
}

public struct PrivacySettingsActions: Sendable {
    public var openPermission: @MainActor @Sendable (String) -> Void
    public var openPolicy: @MainActor @Sendable () -> Void
    public var openTerms: @MainActor @Sendable () -> Void
    public var deleteModels: @MainActor @Sendable () -> Void
    public var resetSettings: @MainActor @Sendable () -> Void

    public init(
        openPermission: @escaping @MainActor @Sendable (String) -> Void = { _ in },
        openPolicy: @escaping @MainActor @Sendable () -> Void = {},
        openTerms: @escaping @MainActor @Sendable () -> Void = {},
        deleteModels: @escaping @MainActor @Sendable () -> Void = {},
        resetSettings: @escaping @MainActor @Sendable () -> Void = {}
    ) {
        self.openPermission = openPermission
        self.openPolicy = openPolicy
        self.openTerms = openTerms
        self.deleteModels = deleteModels
        self.resetSettings = resetSettings
    }
}

public struct PrivacySettingsView: View {
    private typealias S = PrivacySettingsViewState

    private let state: PrivacySettingsViewState
    private let actions: PrivacySettingsActions
    @State private var confirmDelete = false
    @State private var confirmReset = false

    public init(state: PrivacySettingsViewState, actions: PrivacySettingsActions) {
        self.state = state
        self.actions = actions
    }

    public var body: some View {
        SettingsPane {
            Section {
                Text(S.statement)
                    .haloTextStyle(HaloTokens.Typography.body)
                    .foregroundStyle(HaloTokens.Color.ink.color)
                SettingsLine(text: S.statementDetail)
            }
            Section {
                ForEach(state.permissions) { permission in
                    HStack(alignment: .firstTextBaseline, spacing: HaloTokens.Spacing.sm) {
                        StatusGlyph(permission.status)
                        Text(permission.name)
                            .haloTextStyle(HaloTokens.Typography.body)
                            .foregroundStyle(HaloTokens.Color.ink.color)
                        Spacer(minLength: HaloTokens.Spacing.sm)
                        Text(permission.words)
                            .haloTextStyle(HaloTokens.Typography.callout)
                            .foregroundStyle(HaloTokens.Color.ink2.color)
                        Button(permission.actionTitle) { actions.openPermission(permission.id) }
                    }
                }
                if let line = state.hotkeyLine {
                    SettingsLine(text: line)
                }
            } header: {
                Text(S.permissionsTitle)
            }
            Section {
                SettingsLine(text: S.leavesDetail)
            } header: {
                Text(S.leavesTitle)
            }
            Section {
                Button(S.policyTitle) { actions.openPolicy() }
                Button(S.termsTitle) { actions.openTerms() }
                Button(S.deleteModelsTitle, role: .destructive) { confirmDelete = true }
                Button(S.resetSettingsTitle, role: .destructive) { confirmReset = true }
            } header: {
                Text(S.dataTitle)
            }
        }
        .confirmationDialog(S.deleteModelsTitle, isPresented: $confirmDelete, titleVisibility: .visible) {
            Button(S.deleteModelsTitle, role: .destructive) { actions.deleteModels() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(S.deleteModelsConfirm)
        }
        .confirmationDialog(S.resetSettingsTitle, isPresented: $confirmReset, titleVisibility: .visible) {
            Button(S.resetSettingsTitle, role: .destructive) { actions.resetSettings() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(S.resetSettingsConfirm)
        }
    }
}
