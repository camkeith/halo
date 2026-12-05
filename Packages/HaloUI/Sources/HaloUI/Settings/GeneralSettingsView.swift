import SwiftUI

/// What the Settings window's General pane shows (add-dictation design.md D11, D14): one row, "Open Halo at login",
/// bound to the login item's status.
public struct GeneralSettingsViewState: Sendable, Equatable {
    /// `SMAppService.Status` as the pane needs it.
    public enum LoginItem: String, Sendable, Equatable, CaseIterable {
        case enabled, notRegistered, requiresApproval, notFound
    }

    public var loginItem: LoginItem

    public init(loginItem: LoginItem) {
        self.loginItem = loginItem
    }

    public static let openAtLoginTitle = "Open Halo at login"
    public static let footer = "Your dictation keys work only while Halo is running."
    public static let openLoginItemsTitle = "Open Login Items Settings"
    public static let appearanceTitle = "Appearance"
    public static let appearanceLine = "Halo follows the system appearance."
    public static let menuBarTitle = "Menu bar"
    public static let menuBarLine = "Halo keeps an item in the menu bar while it is running."
    public static let setupTitle = "Setup"
    public static let rerunTitle = "Run Setup Again"
    public static let rerunConfirm =
        "Halo opens the setup window. Your models and dictation settings stay."

    /// The toggle reads on while Halo is registered, approved or waiting for approval.
    public var openAtLogin: Bool { loginItem == .enabled || loginItem == .requiresApproval }

    /// The approval line, shown while macOS waits for the user in Login Items.
    public var approvalLine: String? {
        loginItem == .requiresApproval ? "macOS needs your approval in Login Items." : nil
    }
}

/// The General pane's actions; defaults do nothing, for fixtures.
public struct GeneralSettingsActions: Sendable {
    public var setOpenAtLogin: @MainActor @Sendable (Bool) -> Void
    public var openLoginItems: @MainActor @Sendable () -> Void
    public var rerunSetup: @MainActor @Sendable () -> Void

    public init(
        setOpenAtLogin: @escaping @MainActor @Sendable (Bool) -> Void = { _ in },
        openLoginItems: @escaping @MainActor @Sendable () -> Void = {},
        rerunSetup: @escaping @MainActor @Sendable () -> Void = {}
    ) {
        self.setOpenAtLogin = setOpenAtLogin
        self.openLoginItems = openLoginItems
        self.rerunSetup = rerunSetup
    }
}

/// The Settings window's General pane: the login item toggle, its approval line with Open Login Items Settings, and
/// the footer, in the same grouped form chrome as the Dictation pane.
public struct GeneralSettingsView: View {
    private typealias S = GeneralSettingsViewState

    private let state: GeneralSettingsViewState
    private let actions: GeneralSettingsActions
    @State private var confirmSetup = false

    public init(state: GeneralSettingsViewState, actions: GeneralSettingsActions) {
        self.state = state
        self.actions = actions
    }

    public var body: some View {
        SettingsPane {
            Section {
                Toggle(S.openAtLoginTitle, isOn: binding(state.openAtLogin, actions.setOpenAtLogin))
                if let line = state.approvalLine {
                    SettingsActionLine(text: line, title: S.openLoginItemsTitle, action: actions.openLoginItems)
                }
            } footer: {
                SettingsLine(text: S.footer)
            }
            Section {
                SettingsLine(text: S.appearanceLine)
            } header: {
                Text(S.appearanceTitle)
            }
            Section {
                SettingsLine(text: S.menuBarLine)
            } header: {
                Text(S.menuBarTitle)
            }
            Section {
                Button(S.rerunTitle) { confirmSetup = true }
            } header: {
                Text(S.setupTitle)
            }
        }
        .confirmationDialog(S.rerunTitle, isPresented: $confirmSetup, titleVisibility: .visible) {
            Button(S.rerunTitle) { actions.rerunSetup() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(S.rerunConfirm)
        }
    }
}
