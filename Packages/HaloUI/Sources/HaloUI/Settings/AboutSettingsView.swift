import SwiftUI

/// About: version, the thick mark, Halo's own license, model attribution and the licenses of software Halo ships
/// with. Privacy Policy and Terms open inside Halo. GitHub, the license text and the licensing page open in the
/// browser.
public struct AboutSettingsViewState: Sendable, Equatable {
    public struct Credit: Sendable, Equatable, Identifiable {
        public var id: String
        public var name: String
        public var detail: String
        /// The bundled license text Halo shows for this credit, by document id; nil when none is bundled.
        public var license: String?

        public init(id: String, name: String, detail: String, license: String? = nil) {
            self.id = id
            self.name = name
            self.detail = detail
            self.license = license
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
        Credit(id: "mlx", name: "mlx-swift", detail: "MIT license."),
        Credit(id: "huggingface", name: "swift-huggingface", detail: "Apache License 2.0."),
        Credit(id: "mlx-lm", name: "mlx-swift-lm", detail: "MIT license."),
        Credit(id: "transformers", name: "swift-transformers", detail: "Apache License 2.0."),
        Credit(id: "jinja", name: "swift-jinja", detail: "Apache License 2.0."),
        Credit(id: "collections", name: "swift-collections", detail: "Apache License 2.0."),
        Credit(id: "yyjson", name: "yyjson", detail: "MIT license."),
        Credit(id: "llama", name: "llama.cpp and ggml", detail: "MIT license. Included with Halo."),
        Credit(id: "grdb", name: "GRDB", detail: "MIT license."),
        Credit(id: "sqlcipher", name: "SQLCipher", detail: "BSD 3-Clause license."),
        Credit(id: "crypto", name: "swift-crypto", detail: "Apache License 2.0."),
        Credit(id: "eventsource", name: "EventSource", detail: "MIT license."),
        Credit(id: "numerics", name: "Swift Numerics", detail: "Apache License 2.0."),
        Credit(
            id: "swift-markdown", name: "swift-markdown", detail: "Apache License 2.0.",
            license: "swift-markdown-license"),
        Credit(id: "cmark-gfm", name: "cmark-gfm", detail: "BSD 2-Clause License.", license: "cmark-gfm-license"),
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
    public var openLicense: @MainActor @Sendable () -> Void
    public var openLicensing: @MainActor @Sendable () -> Void
    /// Shows a bundled third-party license text inside Halo, by document id (add-notes-editor D21).
    public var openCreditLicense: @MainActor @Sendable (String) -> Void

    public init(
        openPolicy: @escaping @MainActor @Sendable () -> Void = {},
        openTerms: @escaping @MainActor @Sendable () -> Void = {},
        openSource: @escaping @MainActor @Sendable () -> Void = {},
        openIssues: @escaping @MainActor @Sendable () -> Void = {},
        openLicense: @escaping @MainActor @Sendable () -> Void = {},
        openLicensing: @escaping @MainActor @Sendable () -> Void = {},
        openCreditLicense: @escaping @MainActor @Sendable (String) -> Void = { _ in }
    ) {
        self.openPolicy = openPolicy
        self.openTerms = openTerms
        self.openSource = openSource
        self.openIssues = openIssues
        self.openLicense = openLicense
        self.openLicensing = openLicensing
        self.openCreditLicense = openCreditLicense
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
    public static let copyrightLine = "Copyright 2026 CSK Venture Holdings, Inc."
    public static let licenseLine =
        "Halo is licensed by CSK Venture Holdings, Inc. under the PolyForm Small Business License 1.0.0. It is free for organizations with "
        + "fewer than 100 people and less than 1,000,000 USD (2019) revenue in the prior tax year, and the Terms "
        + "of Service also allow personal use. Organizations at or over either limit need a commercial license."
    public static let licenseTitle = "License text on GitHub"
    public static let licensingTitle = "Free use and commercial licenses on GitHub"
    /// A credit's bundled license, shown inside Halo.
    public static let creditLicenseTitle = "License"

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
                SettingsLine(text: Self.copyrightLine)
                SettingsLine(text: Self.licenseLine)
                BrowserButton(Self.licenseTitle) { actions.openLicense() }
                BrowserButton(Self.licensingTitle) { actions.openLicensing() }
            } header: {
                Text("License")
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
                    HStack(alignment: .firstTextBaseline, spacing: HaloTokens.Spacing.md) {
                        VStack(alignment: .leading, spacing: HaloTokens.Spacing.xxs) {
                            Text(credit.name)
                                .haloTextStyle(HaloTokens.Typography.body)
                                .foregroundStyle(HaloTokens.Color.ink.color)
                            SettingsLine(text: credit.detail)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        if let license = credit.license {
                            // Opens the license text in a Halo window, never the browser.
                            Button(Self.creditLicenseTitle) { actions.openCreditLicense(license) }
                                .accessibilityLabel("\(credit.name) \(Self.creditLicenseTitle)")
                        }
                    }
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
