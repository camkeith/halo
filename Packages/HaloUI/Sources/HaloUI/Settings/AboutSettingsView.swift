import SwiftUI

/// About: version, the thick mark, model attribution and the licenses of software Halo ships with. Privacy Policy
/// and Terms open inside Halo. GitHub opens in the browser.
public struct AboutSettingsViewState: Sendable, Equatable {
    public struct Credit: Sendable, Equatable, Identifiable {
        public var id: String
        public var name: String
        public var detail: String

        public init(id: String, name: String, detail: String) {
            self.id = id
            self.name = name
            self.detail = detail
        }
    }

    public var version: String
    public var build: String
    public var models: [Credit]

    public var versionLine: String { "Version \(version) (\(build))" }

    /// Software whose license is fixed in this build. Model rows come from the registry.
    public static let software: [Credit] = [
        Credit(id: "archivo", name: "Archivo", detail: "SIL Open Font License 1.1. Included with Halo."),
        Credit(id: "martian", name: "Martian Mono", detail: "SIL Open Font License 1.1. Included with Halo."),
        Credit(id: "shortcuts", name: "KeyboardShortcuts", detail: "MIT license."),
        Credit(id: "fluidaudio", name: "FluidAudio", detail: "Apache License 2.0."),
        Credit(id: "mlx", name: "mlx-swift", detail: "Apache License 2.0."),
        Credit(id: "huggingface", name: "swift-huggingface", detail: "Apache License 2.0."),
        Credit(id: "mlx-lm", name: "mlx-swift-lm", detail: "MIT license."),
        Credit(id: "transformers", name: "swift-transformers", detail: "Apache License 2.0."),
        Credit(id: "jinja", name: "swift-jinja", detail: "Apache License 2.0."),
        Credit(id: "collections", name: "swift-collections", detail: "Apache License 2.0."),
        Credit(id: "yyjson", name: "yyjson", detail: "MIT license."),
        Credit(id: "llama", name: "llama.cpp and ggml", detail: "MIT license. Included with Halo."),
    ]

    public init(version: String, build: String, models: [Credit]) {
        self.version = version
        self.build = build
        self.models = models
    }
}

public struct AboutSettingsActions: Sendable {
    public var openPolicy: @MainActor @Sendable () -> Void
    public var openTerms: @MainActor @Sendable () -> Void
    public var openSource: @MainActor @Sendable () -> Void
    public var openIssues: @MainActor @Sendable () -> Void
    public var openSparkleNotice: (@MainActor @Sendable () -> Void)?

    public init(
        openPolicy: @escaping @MainActor @Sendable () -> Void = {},
        openTerms: @escaping @MainActor @Sendable () -> Void = {},
        openSource: @escaping @MainActor @Sendable () -> Void = {},
        openIssues: @escaping @MainActor @Sendable () -> Void = {},
        openSparkleNotice: (@MainActor @Sendable () -> Void)? = nil
    ) {
        self.openPolicy = openPolicy
        self.openTerms = openTerms
        self.openSource = openSource
        self.openIssues = openIssues
        self.openSparkleNotice = openSparkleNotice
    }
}

public struct AboutSettingsView: View {
    private let state: AboutSettingsViewState
    private let actions: AboutSettingsActions
    @Environment(\.colorScheme) private var colorScheme

    public static let sourceTitle = "View source on GitHub"
    public static let issuesTitle = "Open Halo issues"
    public static let policyTitle = "Privacy Policy"
    public static let termsTitle = "Terms of Service"
    public static let sparkleNoticeTitle = "Sparkle License and Notices"

    public init(state: AboutSettingsViewState, actions: AboutSettingsActions) {
        self.state = state
        self.actions = actions
    }

    public var body: some View {
        SettingsPane {
            Section {
                mark
                Text("Halo")
                    .haloTextStyle(HaloTokens.Typography.titleEmpty)
                    .foregroundStyle(HaloTokens.Color.ink.color)
                SettingsLine(text: state.versionLine)
                Button(Self.policyTitle) { actions.openPolicy() }
                Button(Self.termsTitle) { actions.openTerms() }
                BrowserButton(Self.sourceTitle) { actions.openSource() }
                BrowserButton(Self.issuesTitle) { actions.openIssues() }
            }
            Section {
                ForEach(state.models) { credit in
                    VStack(alignment: .leading, spacing: HaloTokens.Spacing.xxs) {
                        Text(credit.name)
                            .haloTextStyle(HaloTokens.Typography.body)
                            .foregroundStyle(HaloTokens.Color.ink.color)
                        SettingsLine(text: credit.detail)
                    }
                }
            } header: {
                Text("Models")
            }
            Section {
                ForEach(AboutSettingsViewState.software) { credit in
                    VStack(alignment: .leading, spacing: HaloTokens.Spacing.xxs) {
                        Text(credit.name)
                            .haloTextStyle(HaloTokens.Typography.body)
                            .foregroundStyle(HaloTokens.Color.ink.color)
                        SettingsLine(text: credit.detail)
                    }
                }
                if let openNotice = actions.openSparkleNotice {
                    Button(Self.sparkleNoticeTitle, action: openNotice)
                }
            } header: {
                Text("Acknowledgements")
            }
        }
    }

    @ViewBuilder private var mark: some View {
        if let image = HaloBrand.largeMark(dark: colorScheme == .dark) {
            Image(nsImage: image)
                .resizable()
                .interpolation(.high)
                .frame(width: 64, height: 64)
                .accessibilityLabel("Halo")
        }
    }
}
