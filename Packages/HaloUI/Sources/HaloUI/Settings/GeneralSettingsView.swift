import SwiftUI

/// What the Settings window's General pane shows (add-dictation design.md D11, D14): "Open Halo at login", bound to
/// the login item's status, the Notices rows (improve-notch-island D20), and the Updates rows in a build that can
/// update (add-release-pipeline D6).
public struct GeneralSettingsViewState: Sendable, Equatable {
    /// `SMAppService.Status` as the pane needs it.
    public enum LoginItem: String, Sendable, Equatable, CaseIterable {
        case enabled, notRegistered, requiresApproval, notFound
    }

    /// The Updates section; only a Distribution build with strict feed settings has one.
    public struct Updates: Sendable, Equatable {
        public var automatic: Bool
        public var offline: Bool

        public init(automatic: Bool, offline: Bool) {
            self.automatic = automatic
            self.offline = offline
        }
    }

    /// "Keep notices on screen" (improve-notch-island D20). Raw values match the stored `notices.keepOnScreen`.
    public enum KeepNotices: String, Sendable, Equatable, CaseIterable, Identifiable {
        case standard, longer, untilClosed

        public var id: String { rawValue }

        public var title: String {
            switch self {
            case .standard: "Standard"
            case .longer: "Longer"
            case .untilClosed: "Until I close them"
            }
        }
    }

    /// "Announce when listening starts" (improve-notch-island D18). Raw values match `notices.announceListening`.
    public enum AnnounceListening: String, Sendable, Equatable, CaseIterable, Identifiable {
        case headphonesElseTone, always, tone, never

        public var id: String { rawValue }

        public var title: String {
            switch self {
            case .headphonesElseTone: "Speak on headphones, tone on speakers"
            case .always: "Always speak"
            case .tone: "Tone only"
            case .never: "Never"
            }
        }
    }

    /// The Notices section: it applies to the notch and the floating bar.
    public struct Notices: Sendable, Equatable {
        public var showAttention: Bool
        public var showBackground: Bool
        public var keep: KeepNotices
        public var announceListening: AnnounceListening

        public init(
            showAttention: Bool = true, showBackground: Bool = true, keep: KeepNotices = .standard,
            announceListening: AnnounceListening = .headphonesElseTone
        ) {
            self.showAttention = showAttention
            self.showBackground = showBackground
            self.keep = keep
            self.announceListening = announceListening
        }
    }

    public var loginItem: LoginItem
    /// macOS refused the last change to the login item (add-startup-setting D4).
    public var loginItemFailed: Bool
    /// Write short titles (add-notes-ai D19), off by default.
    public var writeShortTitles: Bool
    /// A language model is installed and ready, so titles can actually be written.
    public var hasLanguageModel: Bool
    /// Halo's menu bar icon is parked behind the camera housing (improve-notch-island D7).
    public var menuBarIconHidden: Bool
    public var notices: Notices
    public var updates: Updates?

    public init(
        loginItem: LoginItem, loginItemFailed: Bool = false, menuBarIconHidden: Bool = false,
        notices: Notices = Notices(), updates: Updates? = nil, writeShortTitles: Bool = false,
        hasLanguageModel: Bool = true
    ) {
        self.loginItem = loginItem
        self.loginItemFailed = loginItemFailed
        self.writeShortTitles = writeShortTitles
        self.hasLanguageModel = hasLanguageModel
        self.menuBarIconHidden = menuBarIconHidden
        self.notices = notices
        self.updates = updates
    }

    public static let noticesTitle = "Notices"
    public static let showAttentionTitle = "Show when Halo needs attention"
    public static let showBackgroundTitle = "Show background notices"
    public static let keepNoticesTitle = "Keep notices on screen"
    public static let announceTitle = "Announce when listening starts"
    public static let announceFootnote =
        "By default, Halo plays a tone on speakers: the microphone may hear VoiceOver and type its words."
    public static let noticesFooter = "Notices about a dictation you just made always show."

    public static let titlesTitle = "Titles"
    public static let writeShortTitlesTitle = "Write short titles"
    public static let writeShortTitlesFootnote =
        "Written on this Mac, only while a language model from Models is already in memory."
    public static let writeShortTitlesNeedsModel = "Needs a language model."
    public static let openModelsTitle = "Models\u{2026}"

    public static let openAtLoginTitle = "Open Halo at login"
    public static let footer =
        "Halo starts without opening its window. It keeps running while your Mac sleeps, so your dictation keys work "
        + "after it wakes. If you quit Halo, they stop until you open it again."
    public static let openLoginItemsTitle = "Open Login Items Settings"
    public static let appearanceTitle = "Appearance"
    public static let appearanceLine = "Halo follows the system appearance."
    public static let menuBarTitle = "Menu bar"
    public static let menuBarLine = "Halo keeps an item in the menu bar while it is running."
    public static let menuBarHiddenLine = "Halo's menu bar icon is hidden behind the camera."
    public static let openMenuBarTitle = "System Settings \u{203A} Menu Bar"
    public static let setupTitle = "Setup"
    public static let rerunTitle = "Run Setup Again"
    public static let rerunConfirm =
        "Halo opens the setup window. Your models and dictation settings stay."

    /// The toggle reads on while Halo is registered, approved or waiting for approval.
    public var openAtLogin: Bool { loginItem == .enabled || loginItem == .requiresApproval }

    /// The line under the toggle: macOS refused the change, or waits for the user in Login Items.
    public var loginItemLine: String? {
        if loginItemFailed { return "macOS couldn't change this setting. Try it in Login Items." }
        return loginItem == .requiresApproval ? "macOS needs your approval in Login Items." : nil
    }
}

/// The General pane's actions; defaults do nothing, for fixtures.
public struct GeneralSettingsActions: Sendable {
    public var setOpenAtLogin: @MainActor @Sendable (Bool) -> Void
    public var openLoginItems: @MainActor @Sendable () -> Void
    public var rerunSetup: @MainActor @Sendable () -> Void
    /// Records an explicit choice: on is automatic checks, off keeps labeled manual checks.
    public var setAutomaticUpdates: @MainActor @Sendable (Bool) -> Void
    public var checkForUpdates: @MainActor @Sendable () -> Void
    public var openMenuBarSettings: @MainActor @Sendable () -> Void
    public var setShowAttention: @MainActor @Sendable (Bool) -> Void
    public var setShowBackground: @MainActor @Sendable (Bool) -> Void
    public var setKeepNotices: @MainActor @Sendable (GeneralSettingsViewState.KeepNotices) -> Void
    public var setAnnounceListening: @MainActor @Sendable (GeneralSettingsViewState.AnnounceListening) -> Void
    /// Write short titles (add-notes-ai D19). Off deletes the titles Halo wrote.
    public var setWriteShortTitles: @MainActor @Sendable (Bool) -> Void
    public var openModels: @MainActor @Sendable () -> Void

    public init(
        setOpenAtLogin: @escaping @MainActor @Sendable (Bool) -> Void = { _ in },
        openLoginItems: @escaping @MainActor @Sendable () -> Void = {},
        rerunSetup: @escaping @MainActor @Sendable () -> Void = {},
        setAutomaticUpdates: @escaping @MainActor @Sendable (Bool) -> Void = { _ in },
        checkForUpdates: @escaping @MainActor @Sendable () -> Void = {},
        openMenuBarSettings: @escaping @MainActor @Sendable () -> Void = {},
        setShowAttention: @escaping @MainActor @Sendable (Bool) -> Void = { _ in },
        setShowBackground: @escaping @MainActor @Sendable (Bool) -> Void = { _ in },
        setKeepNotices: @escaping @MainActor @Sendable (GeneralSettingsViewState.KeepNotices) -> Void = { _ in },
        setAnnounceListening: @escaping @MainActor @Sendable (GeneralSettingsViewState.AnnounceListening) -> Void =
            { _ in },
        setWriteShortTitles: @escaping @MainActor @Sendable (Bool) -> Void = { _ in },
        openModels: @escaping @MainActor @Sendable () -> Void = {}
    ) {
        self.setOpenAtLogin = setOpenAtLogin
        self.openLoginItems = openLoginItems
        self.rerunSetup = rerunSetup
        self.setAutomaticUpdates = setAutomaticUpdates
        self.checkForUpdates = checkForUpdates
        self.openMenuBarSettings = openMenuBarSettings
        self.setShowAttention = setShowAttention
        self.setShowBackground = setShowBackground
        self.setKeepNotices = setKeepNotices
        self.setAnnounceListening = setAnnounceListening
        self.setWriteShortTitles = setWriteShortTitles
        self.openModels = openModels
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
                if let line = state.loginItemLine {
                    SettingsActionLine(text: line, title: S.openLoginItemsTitle, action: actions.openLoginItems)
                }
            } footer: {
                SettingsLine(text: S.footer)
            }
            notices
            titles
            Section {
                SettingsLine(text: S.appearanceLine)
            } header: {
                Text(S.appearanceTitle)
            }
            Section {
                SettingsLine(text: S.menuBarLine)
                if state.menuBarIconHidden {
                    HStack(alignment: .firstTextBaseline, spacing: HaloTokens.Spacing.md) {
                        SettingsLine(text: S.menuBarHiddenLine)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Button(action: actions.openMenuBarSettings) {
                            Label(S.openMenuBarTitle, systemImage: "arrow.up.forward.app")
                        }
                    }
                }
            } header: {
                Text(S.menuBarTitle)
            }
            if let updates = state.updates {
                Section {
                    Toggle(UpdateCopy.toggleTitle, isOn: binding(updates.automatic, actions.setAutomaticUpdates))
                    Button(UpdateCopy.checkNowTitle) { actions.checkForUpdates() }
                        .disabled(updates.offline)
                    if updates.offline {
                        SettingsLine(text: UpdateCopy.offlineLine)
                    }
                } header: {
                    Text(UpdateCopy.settingsTitle)
                } footer: {
                    VStack(alignment: .leading, spacing: HaloTokens.Spacing.xs) {
                        LeavesMacCartouche(UpdateCopy.destinationLine)
                        SettingsLine(text: UpdateCopy.disclosureBody)
                    }
                }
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

    /// Write short titles (add-notes-ai D19). Turning it off removes the titles Halo wrote for dictations.
    private var titles: some View {
        Section {
            Toggle(S.writeShortTitlesTitle, isOn: binding(state.writeShortTitles, actions.setWriteShortTitles))
            if !state.hasLanguageModel {
                SettingsActionLine(
                    text: S.writeShortTitlesNeedsModel, title: S.openModelsTitle, action: actions.openModels)
            }
        } header: {
            Text(S.titlesTitle)
        } footer: {
            SettingsLine(text: S.writeShortTitlesFootnote)
        }
    }

    /// Notices (improve-notch-island D20): the notch and the floating bar both follow these rows.
    private var notices: some View {
        Section {
            Toggle(S.showAttentionTitle, isOn: binding(state.notices.showAttention, actions.setShowAttention))
            Toggle(S.showBackgroundTitle, isOn: binding(state.notices.showBackground, actions.setShowBackground))
            Picker(S.keepNoticesTitle, selection: binding(state.notices.keep, actions.setKeepNotices)) {
                ForEach(S.KeepNotices.allCases) { Text($0.title).tag($0) }
            }
            Picker(selection: binding(state.notices.announceListening, actions.setAnnounceListening)) {
                ForEach(S.AnnounceListening.allCases) { Text($0.title).tag($0) }
            } label: {
                Text(S.announceTitle)
                Text(S.announceFootnote)
            }
        } header: {
            Text(S.noticesTitle)
        } footer: {
            SettingsLine(text: S.noticesFooter)
        }
    }
}
