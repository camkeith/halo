import SwiftUI

/// Results for the toolbar query (design.md D9): the problem lines, then hits grouped by kind with
/// "Showing 200 of N", or, in Timeline, the hits in day buckets with the excerpt as each row's second line (D5).
/// Matched runs are semibold ink (never gold) and carry the "match" accessibility attribute. With no hit, the
/// no-result sentence and at most one action.
struct SearchResultsView: View {
    @Binding var state: LibraryWindowState
    let results: SearchResultsState
    let actions: LibraryActions
    let canOpen: (LibraryRoute) -> Bool
    let asTimeline: Bool

    var body: some View {
        if let noResult = results.noResult {
            NoResultView(problems: results.problems, noResult: noResult) { action in
                switch action {
                case .searchAllTime: state.lens.range = nil
                case .searchEverything: state.select(.section(.home))
                }
            }
        } else {
            List(selection: $state.selection) {
                ForEach(results.problems, id: \.self) { problem in
                    ProblemLine(problem: problem)
                }
                if asTimeline {
                    ForEach(results.days(calendar: state.calendar, now: state.now)) { day in
                        DayHeaderRow(header: day.header, date: day.date)
                        rows(day.rows)
                    }
                } else {
                    ForEach(results.groups) { group in
                        GroupHeaderRow(title: group.title, capped: group.cappedText)
                        rows(group.rows)
                    }
                }
            }
            .libraryListChrome()
            .contextMenu(forSelectionType: String.self) { ids in
                RowMenu(ids: ids, state: $state, actions: actions, canOpen: canOpen)
            } primaryAction: { ids in
                openFirst(ids, state: &state, canOpen: canOpen)
            }
            .onCopyCommand { copySelection(state: state, actions: actions) }
        }
    }

    /// A dictation's title is its first line, so its excerpt would repeat it: the marked excerpt is the row's one
    /// line instead. Kinds with real titles keep the title and the excerpt under it.
    private func rows(_ rows: [SearchResultRow]) -> some View {
        ForEach(rows) { row in
            let excerptIsTitle = row.kind == .dictation && row.excerpt != nil
            TimelineRowView(
                time: gutter(row),
                title: excerptIsTitle
                    ? Self.styled(row.excerpt ?? [], style: HaloTokens.Typography.body) : AttributedString(row.title),
                detail: excerptIsTitle ? nil : row.excerpt.map { .excerpt(Self.styled($0)) },
                copied: state.copied.contains(row.id), label: row.accessibilityLabel, excerptTitle: excerptIsTitle,
                copy: copyAction(row.kind, row.itemID, actions: actions)
            )
            .tag(row.id)
            .draggable(row.id)
        }
    }

    /// Timeline's day headers carry the day, so its rows show the time. Grouped results are ordered by relevance
    /// across days, so a row from another day shows its day ("3 Dec") instead, as Mail's list does.
    private func gutter(_ row: SearchResultRow) -> String {
        asTimeline || state.calendar.isDate(row.createdAt, inSameDayAs: state.now)
            ? row.time : LibraryFormat.shortDay(row.createdAt, calendar: state.calendar)
    }

    /// The excerpt with its matched runs in semibold ink at `style`'s size and the accessibility attribute "match"
    /// (D9, D21).
    nonisolated static func styled(_ runs: [ExcerptRun], style: TypeStyle = HaloTokens.Typography.caption)
        -> AttributedString
    {
        var result = AttributedString()
        for run in runs {
            var piece = AttributedString(run.text)
            if run.isMatch {
                piece.accessibilityTextCustom = ["match"]
                piece.font = .system(size: style.size, weight: .semibold)
                piece.foregroundColor = HaloTokens.Color.ink.color
            }
            result += piece
        }
        return result
    }
}

/// A kind's heading in the grouped results, with "Showing 200 of 1,204" when capped.
private struct GroupHeaderRow: View {
    let title: String
    let capped: String?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: HaloTokens.Spacing.sm) {
            Text(title)
                .haloTextStyle(HaloTokens.Typography.headline)
                .foregroundStyle(HaloTokens.Color.ink.color)
            if let capped {
                Text(capped)
                    .haloTextStyle(HaloTokens.Typography.monoMeta)
                    .monospacedDigit()
                    .foregroundStyle(HaloTokens.Color.ink2.color)
            }
        }
        .padding(.top, HaloTokens.Spacing.lg)
        .padding(.bottom, HaloTokens.Spacing.xs)
        .listRowInsets(LedgerInsets.row)
        .listRowSeparator(.hidden)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

/// One problem sentence under the field ("Filters work outside parentheses and OR.").
private struct ProblemLine: View {
    let problem: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: HaloTokens.Spacing.xs) {
            Image(systemName: "info.circle")
                .foregroundStyle(HaloTokens.Color.ink2.color)
                .accessibilityHidden(true)
            Text(problem)
                .haloTextStyle(HaloTokens.Typography.caption)
                .foregroundStyle(HaloTokens.Color.ink2.color)
        }
        .padding(.top, HaloTokens.Spacing.sm)
        .listRowInsets(LedgerInsets.row)
        .listRowSeparator(.hidden)
        .accessibilityElement(children: .combine)
    }
}

/// "No matches for 'pricing' in dictations this week." with at most one action (D9), after any problem lines.
private struct NoResultView: View {
    let problems: [String]
    let noResult: SearchNoResult
    let act: @MainActor (SearchNoResult.Action) -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: HaloTokens.Spacing.sm) {
                ForEach(problems, id: \.self) { problem in
                    HStack(alignment: .firstTextBaseline, spacing: HaloTokens.Spacing.xs) {
                        Image(systemName: "info.circle")
                            .accessibilityHidden(true)
                        Text(problem)
                    }
                    .haloTextStyle(HaloTokens.Typography.caption)
                    .foregroundStyle(HaloTokens.Color.ink2.color)
                }
                Text("No matches")
                    .haloTextStyle(HaloTokens.Typography.titleEmpty)
                    .foregroundStyle(HaloTokens.Color.ink.color)
                    .padding(.top, problems.isEmpty ? 0 : HaloTokens.Spacing.md)
                Text(noResult.sentence)
                    .haloTextStyle(HaloTokens.Typography.body)
                    .foregroundStyle(HaloTokens.Color.ink2.color)
                    .fixedSize(horizontal: false, vertical: true)
                if let action = noResult.action {
                    Button(action.title) { act(action) }
                        .buttonStyle(HaloButtonStyle(.secondary))
                        .padding(.top, HaloTokens.Spacing.sm)
                }
            }
            .padding(HaloTokens.Layout.contentInset)
            .frame(idealWidth: HaloTokens.Layout.readingMeasure, maxWidth: .infinity, alignment: .topLeading)
        }
        .scrollBounceBehavior(.basedOnSize)
        .background(HaloTokens.Color.ground.color, ignoresSafeAreaEdges: .all)
    }
}
