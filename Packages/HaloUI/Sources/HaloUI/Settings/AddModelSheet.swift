import SwiftUI

/// Add a Model... in Settings › Models (add-model-browser D4, D11): one page to find a model by its name or by a search,
/// and one that says what it is before anything large is downloaded. Opening the sheet, typing and pasting send
/// nothing; the cartouche stands beside the buttons that do.
public struct AddModelSheet: View {
    public static let size = CGSize(width: 560, height: 440)

    private typealias S = AddModelViewState
    private let state: AddModelViewState
    private let actions: AddModelActions
    /// What is typed stays here, so a key press redraws the sheet and nothing behind it.
    @State private var text: String
    @FocusState private var fieldFocused: Bool

    public init(state: AddModelViewState, actions: AddModelActions) {
        self.state = state
        self.actions = actions
        _text = State(initialValue: state.typed)
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(S.title)
                .haloTextStyle(HaloTokens.Typography.titlePane)
                .foregroundStyle(HaloTokens.Color.ink.color)
                .accessibilityAddTraits(.isHeader)
                .padding(.horizontal, HaloTokens.Spacing.xl2)
                .padding(.top, HaloTokens.Spacing.xl)
                .padding(.bottom, HaloTokens.Spacing.sm)
            if let review = state.review {
                ReviewPage(review: review)
            } else {
                finder
            }
            footer
                .padding(.horizontal, HaloTokens.Spacing.xl2)
                .padding(.top, HaloTokens.Spacing.sm)
                .padding(.bottom, HaloTokens.Spacing.xl)
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .background(HaloTokens.Color.ground.color)
        .defaultFocus($fieldFocused, true)
        .onChange(of: state) { old, new in
            if let words = AddModelViewState.announcement(from: old, to: new) {
                LanguageModelsAnnouncer.post([words])
            }
        }
    }

    // MARK: Find

    private var finder: some View {
        VStack(alignment: .leading, spacing: HaloTokens.Spacing.sm) {
            HStack(spacing: HaloTokens.Spacing.sm) {
                TextField(
                    S.fieldPrompt, text: $text,
                    prompt: Text(S.fieldPrompt).foregroundStyle(HaloTokens.Color.ink3.color)
                )
                .textFieldStyle(.roundedBorder)
                .labelsHidden()
                .autocorrectionDisabled()
                .focused($fieldFocused)
                Button(actions.isRepository(text) ? S.reviewTitle : S.searchTitle) { actions.submit(text) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(text.allSatisfy(\.isWhitespace))
                Button(S.popularTitle) { actions.showPopular() }
            }
            .padding(.horizontal, HaloTokens.Spacing.xl2)
            if let problem = state.problem {
                ProblemLine(text: problem, showsListed: state.showsListed, show: actions.showListed)
                    .padding(.horizontal, HaloTokens.Spacing.xl2)
            }
            if let progress = state.progress {
                HStack(spacing: HaloTokens.Spacing.sm) {
                    ProgressView().controlSize(.small).accessibilityHidden(true)
                    SettingsLine(text: progress)
                }
                .padding(.horizontal, HaloTokens.Spacing.xl2)
            }
            if let hint = state.hint {
                SettingsLine(text: hint)
                    .padding(.horizontal, HaloTokens.Spacing.xl2)
            }
            if let title = state.resultsTitle {
                SettingsLine(text: title)
                    .accessibilityAddTraits(.isHeader)
                    .padding(.horizontal, HaloTokens.Spacing.xl2)
            }
            if state.results.isEmpty {
                Spacer(minLength: 0)
            } else {
                resultList
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private var resultList: some View {
        Form {
            Section {
                ForEach(state.results) { row in
                    ResultRow(row: row) { actions.choose(row.id) }
                }
                if state.hasMore {
                    HStack(spacing: HaloTokens.Spacing.sm) {
                        Button(S.moreTitle) { actions.more() }
                            .disabled(state.isLoadingMore)
                        if state.isLoadingMore {
                            ProgressView().controlSize(.small).accessibilityHidden(true)
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        // The grouped form insets its section by 20 pt; the margin lines it up with the title's 24 pt.
        .contentMargins(.horizontal, HaloTokens.Spacing.xs, for: .scrollContent)
        .contentMargins(.top, 0, for: .scrollContent)
        .scrollBounceBehavior(.basedOnSize)
    }

    // MARK: Buttons

    private var footer: some View {
        HStack(alignment: .center, spacing: HaloTokens.Spacing.sm) {
            if state.review == nil || state.review?.canDownload == true {
                LeavesMacCartouche(state.review == nil ? S.leavesMac : S.downloadLeavesMac)
            }
            Spacer(minLength: 0)
            if state.review != nil {
                Button(S.backTitle) { actions.back() }
            }
            Button(S.cancelTitle, role: .cancel) { actions.close() }
                .keyboardShortcut(.cancelAction)
            if state.review?.canDownload == true {
                Button(S.downloadTitle) { actions.download() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(HaloButtonStyle(.primary, size: .small))
            }
        }
    }
}

/// One result: the repository and its downloads. The whole row is the button that reviews it.
private struct ResultRow: View {
    let row: AddModelViewState.Result
    let choose: @MainActor () -> Void

    var body: some View {
        Button(action: choose) {
            HStack(alignment: .firstTextBaseline, spacing: HaloTokens.Spacing.md) {
                Text(row.id)
                    .haloTextStyle(HaloTokens.Typography.monoCode)
                    .foregroundStyle(HaloTokens.Color.ink.color)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(row.id)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(row.detail)
                    .haloTextStyle(HaloTokens.Typography.callout)
                    .foregroundStyle(HaloTokens.Color.ink2.color)
                    .fixedSize()
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(row.accessibilityLabel)
        .accessibilityHint("Reviews this model")
    }
}

/// Why it stopped, with Show It when the model has a row already.
private struct ProblemLine: View {
    let text: String
    let showsListed: Bool
    let show: @MainActor () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: HaloTokens.Spacing.sm) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(HaloTokens.Color.warning.color)
                .accessibilityHidden(true)
            Text(text)
                .haloTextStyle(HaloTokens.Typography.callout)
                .foregroundStyle(HaloTokens.Color.ink.color)
                .fixedSize(horizontal: false, vertical: true)
            if showsListed {
                Button(AddModelViewState.showTitle, action: show)
                    .controlSize(.small)
            }
        }
    }
}

/// What the model is: its name, the commit Halo pins, the license, and what it needs.
private struct ReviewPage: View {
    let review: AddModelViewState.Review

    var body: some View {
        Form {
            Section {
                ForEach(review.facts) { fact in
                    if let spoken = fact.spoken {
                        row(fact)
                            .help(spoken)
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel("\(fact.label) \(spoken)")
                    } else {
                        row(fact).textSelection(.enabled)
                    }
                }
            }
            if !review.lines.isEmpty {
                Section {
                    ForEach(review.lines, id: \.self) { SettingsLine(text: $0) }
                }
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .contentMargins(.horizontal, HaloTokens.Spacing.xs, for: .scrollContent)
        .contentMargins(.top, 0, for: .scrollContent)
        .scrollBounceBehavior(.basedOnSize)
    }

    private func row(_ fact: AddModelViewState.Fact) -> some View {
        LabeledContent(fact.label) {
            Text(fact.value)
                .haloTextStyle(fact.isIdentifier ? HaloTokens.Typography.monoMeta : HaloTokens.Typography.body)
                .foregroundStyle(HaloTokens.Color.ink2.color)
                .multilineTextAlignment(.trailing)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
