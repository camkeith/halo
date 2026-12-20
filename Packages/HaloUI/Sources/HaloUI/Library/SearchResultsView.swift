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

    @State private var width = HaloTokens.Layout.mainWindowWidthMin / 2

    var body: some View {
        if let noResult = results.noResult, results.similar.isEmpty {
            NoResultView(problems: results.problems, noResult: noResult) { action in
                switch action {
                case .searchAllTime: state.lens.range = nil
                case .searchEverything: state.select(.section(.home))
                }
            }
        } else {
            let width = gutterWidth
            List(selection: $state.selection) {
                ForEach(results.problems, id: \.self) { problem in
                    ProblemLine(problem: problem)
                }
                if let noResult = results.noResult {
                    ProblemLine(problem: noResult.sentence)
                }
                if asTimeline {
                    ForEach(results.days(calendar: state.calendar, now: state.now)) { day in
                        DayHeaderRow(header: day.header, date: day.date)
                        rows(day.rows, gutter: width)
                    }
                } else {
                    ForEach(results.groups) { group in
                        GroupHeaderRow(title: group.title, capped: group.cappedText)
                        rows(group.rows, gutter: width)
                    }
                }
                if !results.similar.isEmpty {
                    GroupHeaderRow(title: SearchResultGroup.similarTitle, capped: nil, note: nil)
                    rows(results.similar, gutter: width, dated: true)
                }
            }
            .libraryListChrome()
            .onGeometryChange(for: CGFloat.self, of: \.size.width) { self.width = $0 }
            .contextMenu(forSelectionType: String.self) { ids in
                RowMenu(ids: ids, state: $state, actions: actions, canOpen: canOpen)
            } primaryAction: { ids in
                openFirst(ids, state: &state, canOpen: canOpen)
            }
            .onCopyCommand(perform: copySelectionCommand(state: $state, actions: actions))
        }
    }

    /// A dictation's title is its first line, so its excerpt would repeat it: the marked excerpt is the row's one
    /// line instead. Kinds with real titles keep the title and the excerpt under it. A dictation keeps its length and
    /// state on the right, as in every other ledger.
    /// `dated` rows mix days, so each shows its date even in Timeline, and kinds, so each says which it is.
    private func rows(_ rows: [SearchResultRow], gutter width: CGFloat, dated: Bool = false) -> some View {
        ForEach(rows) { row in
            let excerptIsTitle = row.kind == .dictation && row.excerpt != nil
            let item = state.item(row.kind, row.itemID)
            let ledger =
                item.map { LibraryViewState.dictationLedger($0, showFineness: state.showFineness) } ?? DictationLedger()
            let excerpt = row.excerpt.map {
                Excerpt.drawn($0, line: lineLength(gutter: width, hasLedger: !ledger.isEmpty))
            }
            let open = libraryRowOpen(row.id, state: $state, canOpen: canOpen)
            TimelineRowView(
                time: gutter(row, dated: dated),
                title: excerptIsTitle
                    ? Self.styled(excerpt ?? [], style: HaloTokens.Typography.body) : AttributedString(row.title),
                caption: excerptIsTitle
                    ? nil : caption(excerpt, kind: row.kind, dated: dated).map { .excerpt(Self.styled($0)) },
                ledger: ledger,
                copied: state.copied.contains(row.id), label: row.accessibilityLabel, excerptTitle: excerptIsTitle,
                gutter: width,
                copy: copyAction(item?.hasCopyText == true, id: row.itemID, actions: actions),
                open: open
            )
            .ledgerRow(selected: state.selection.contains(row.id), open: open)
            // The whole excerpt: the row draws at most two lines of it.
            .help(row.excerpt?.map(\.text).joined() ?? "")
            .tag(row.id)
            .draggable(row.id)
        }
    }

    /// About how many characters of body text fit beside the time and the ledger column, on the low side.
    private func lineLength(gutter: CGFloat, hasLedger: Bool) -> Int {
        let taken =
            gutter + HaloTokens.Layout.contentInset * 2 + TimelineRowView.trailingInset + HaloTokens.Spacing.xl
            + (hasLedger ? 90 : 0)
        return max(24, Int((width - taken) / 7))
    }

    /// Wide enough for a date with its year ("Nov 27, 2025") in Martian Mono 11.
    static let dateGutter: CGFloat = 96

    /// The standard gutter, widened for every row when a grouped row shows a year, so the titles stay in one column.
    private var gutterWidth: CGFloat {
        let year = state.calendar.component(.year, from: state.now)
        let showsYear =
            !asTimeline
            && (results.groups.flatMap(\.rows) + results.similar).contains {
                state.calendar.component(.year, from: $0.createdAt) != year
            }
        return showsYear ? Self.dateGutter : HaloTokens.Layout.transcriptTimestampGutter
    }

    private func caption(_ excerpt: [ExcerptRun]?, kind: ItemKind, dated: Bool) -> [ExcerptRun]? {
        guard dated else { return excerpt }
        let kind = kind.singular.capitalized
        guard let excerpt else { return [ExcerptRun(text: kind, isMatch: false)] }
        return [ExcerptRun(text: kind + " \u{00B7} ", isMatch: false)] + excerpt
    }

    /// Timeline's day headers carry the day, so its rows show the time. Grouped results are the best matches across
    /// days, so every row shows its date ("Dec 3", "Nov 27, 2025"), never a time alone, and the order reads as
    /// relevance rather than a broken sort.
    private func gutter(_ row: SearchResultRow, dated: Bool) -> String {
        asTimeline && !dated ? row.time : LibraryFormat.rowDate(row.createdAt, calendar: state.calendar, now: state.now)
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

/// A kind's heading in the grouped results: the kind, then on the trailing edge "Best matches", which says the rows
/// are ordered by relevance, with "showing 200 of 1,204" when capped.
private struct GroupHeaderRow: View {
    let title: String
    let capped: String?
    var note: String? = SearchResultGroup.orderTitle

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            Text(title)
                .haloTextStyle(HaloTokens.Typography.headline)
                .foregroundStyle(HaloTokens.Color.ink.color)
            Spacer(minLength: HaloTokens.Spacing.sm)
            let trailing = [note, capped].compactMap(\.self).joined(separator: " \u{00B7} ")
            // An empty text still takes a line below the title's baseline, which made the heading taller.
            if !trailing.isEmpty {
                Text(trailing)
                    .haloTextStyle(HaloTokens.Typography.monoMeta)
                    .monospacedDigit()
                    .foregroundStyle(HaloTokens.Color.ink3.color)
                    .lineLimit(1)
                    .padding(.trailing, TimelineRowView.trailingInset)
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
