import HaloCore
import SwiftUI

/// One kind of writing's style, as a sheet from the Writing style section (add-writing-styles-and-languages D6):
/// Style, Final period, lowercase sentence starts, the kind's apps, and Restore Defaults. Very casual sets the final
/// period and the capitals itself, so those two rows read as set and disabled. An app that is also in "Keep my
/// wording in" says so, because that list wins over any kind.
public struct WritingStyleSheet: View {
    private typealias S = WritingStyleRowsState

    public static let width: CGFloat = 460

    private let row: WritingStyleRowsState.Row
    private let actions: DictationSettingsActions
    private let appIcon: @MainActor (String) -> Image
    private let close: @MainActor () -> Void

    public init(
        row: WritingStyleRowsState.Row, actions: DictationSettingsActions,
        appIcon: @escaping @MainActor (String) -> Image, close: @escaping @MainActor () -> Void
    ) {
        self.row = row
        self.actions = actions
        self.appIcon = appIcon
        self.close = close
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: HaloTokens.Spacing.lg) {
            Text(row.title)
                .haloTextStyle(HaloTokens.Typography.headline)
                .foregroundStyle(HaloTokens.Color.ink.color)
            Form {
                Section {
                    style
                    period
                    lowercase
                }
                if row.kind.hasApps { apps }
                if !row.learned.isEmpty { learned }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
            if !HaloEdition.isAppStore, row.finalPeriod != .keep {
                SettingsLine(text: S.repairFootnote)
            }
            HStack(spacing: HaloTokens.Spacing.sm) {
                Button(S.restoreDefaultsTitle) { actions.restoreKind(row.kind) }
                    .disabled(!row.isCustomized)
                Spacer(minLength: 0)
                Button(S.doneTitle, action: close)
                    .buttonStyle(HaloButtonStyle(.primary, size: .small))
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(HaloTokens.Spacing.lg)
        .frame(width: Self.width, alignment: .leading)
        .background(HaloTokens.Color.surface.color)
    }

    private var styleBinding: Binding<CleanupStyle> {
        Binding(get: { row.preset }, set: { actions.setWritingPreset(row.kind, $0) })
    }

    private var periodBinding: Binding<FinalPeriod> {
        Binding(get: { row.finalPeriod }, set: { actions.setWritingFinalPeriod(row.kind, $0) })
    }

    private var lowercaseBinding: Binding<Bool> {
        Binding(get: { row.lowercase }, set: { actions.setWritingLowercase(row.kind, $0) })
    }

    private var style: some View {
        Picker(S.styleTitle, selection: styleBinding) {
            ForEach(CleanupRowsState.Style.allCases) { style in
                VStack(alignment: .leading, spacing: HaloTokens.Spacing.xxs) {
                    Text(style.title)
                    Text(style.description)
                        .haloTextStyle(HaloTokens.Typography.callout)
                        .foregroundStyle(HaloTokens.Color.ink2.color)
                }
                .padding(.bottom, HaloTokens.Spacing.xs)
                .tag(CleanupStyle(rawValue: style.rawValue) ?? .standard)
            }
        }
        .pickerStyle(.radioGroup)
    }

    private var period: some View {
        Picker(S.finalPeriodTitle, selection: periodBinding) {
            ForEach(FinalPeriod.allCases) { Text($0.title).tag($0) }
        }
        .disabled(row.forcesFields)
    }

    private var lowercase: some View {
        Toggle(S.lowercaseTitle, isOn: lowercaseBinding)
            .disabled(row.forcesFields)
    }

    private var apps: some View {
        Section {
            ForEach(row.apps) { app in
                HStack(spacing: HaloTokens.Spacing.sm) {
                    appIcon(app.iconKey)
                        .resizable()
                        .frame(width: 20, height: 20)
                        .accessibilityHidden(true)
                    Text(app.name).frame(maxWidth: .infinity, alignment: .leading)
                    if app.keepsWording {
                        Text(S.keepsWordingCaption)
                            .haloTextStyle(HaloTokens.Typography.callout)
                            .foregroundStyle(HaloTokens.Color.ink2.color)
                    }
                    Button {
                        actions.removeAppFromKind(row.kind, app.id)
                    } label: {
                        Image(systemName: "minus.circle")
                    }
                    .buttonStyle(.borderless)
                    .help(app.removeLabel)
                    .accessibilityLabel(app.removeLabel)
                }
            }
            HStack {
                Button(S.addAppTitle) { actions.addAppToKind(row.kind) }
                Spacer(minLength: 0)
            }
        } header: {
            Text(S.appsTitle)
        }
    }

    private var learned: some View {
        Section {
            ForEach(row.learned) { habit in
                LabeledContent {
                    Button(S.undoTitle) { actions.undoLearnedStyle(row.kind, habit.trait) }
                } label: {
                    Text(habit.line).foregroundStyle(HaloTokens.Color.ink2.color)
                }
            }
        }
    }
}
