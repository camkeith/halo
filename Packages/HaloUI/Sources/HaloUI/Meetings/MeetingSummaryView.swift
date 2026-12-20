import SwiftUI

/// The Summary tab: the opening, decisions, action items and topics, each line with the moments it came from. The
/// machine's words are New York; a line the person rewrote is SF Pro. Gold is only on the citations and the hallmark.
struct MeetingSummaryView: View {
    let state: MeetingSummaryViewState
    let perform: @MainActor @Sendable (MeetingSummaryAction) -> Void
    /// Shows a citation's words in the transcript.
    let cite: @MainActor (MeetingSummaryAnchor) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: HaloTokens.Spacing.xl2) {
            if let progress = state.progress {
                HStack(alignment: .firstTextBaseline, spacing: HaloTokens.Spacing.sm) {
                    Group {
                        if progress.isWriting {
                            TranscribingMark(size: 16)
                        } else {
                            Image(systemName: "hourglass")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(HaloTokens.Color.ink3.color)
                                .frame(width: 16, height: 16)
                        }
                    }
                    .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4 }
                    .accessibilityHidden(true)
                    sentence(progress.text, progress.detail)
                    Spacer(minLength: HaloTokens.Spacing.sm)
                    Button("Cancel") { perform(.cancel) }
                        .buttonStyle(HaloButtonStyle(.secondary, size: .small))
                        .accessibilityLabel("Cancel summary")
                }
            }
            if let notice = state.notice {
                HStack(alignment: .firstTextBaseline, spacing: HaloTokens.Spacing.sm) {
                    StatusGlyph(notice.status)
                    sentence(notice.text, notice.detail)
                    Spacer(minLength: HaloTokens.Spacing.sm)
                    if let button = notice.button {
                        Button(button.title) {
                            perform(button == .openModels ? .openModels : .summarize(template: state.template))
                        }
                        .buttonStyle(HaloButtonStyle(state.content == nil ? .primary : .secondary, size: .small))
                    }
                }
            }
            if let content = state.content {
                written(content)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func sentence(_ text: String, _ detail: String?) -> some View {
        VStack(alignment: .leading, spacing: HaloTokens.Spacing.xs) {
            Text(text)
                .haloTextStyle(HaloTokens.Typography.body)
                .foregroundStyle(HaloTokens.Color.ink.color)
            if let detail {
                Text(detail)
                    .haloTextStyle(HaloTokens.Typography.callout)
                    .foregroundStyle(HaloTokens.Color.ink2.color)
                    .monospacedDigit()
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private func written(_ content: MeetingSummaryViewState.Content) -> some View {
        if !content.overview.isEmpty {
            VStack(alignment: .leading, spacing: HaloTokens.Spacing.sm) {
                heading("Summary")
                ForEach(content.overview) { line($0) }
            }
        }
        // An empty section stays out. The checks may have refused what the model found, so "no decisions" could be false.
        if content.isEmpty { nothing(MeetingSummaryViewState.nothing) }
        if !content.decisions.isEmpty {
            VStack(alignment: .leading, spacing: HaloTokens.Spacing.sm) {
                heading("Decisions")
                ForEach(content.decisions) { decision in
                    HStack(alignment: .firstTextBaseline, spacing: HaloTokens.Spacing.sm) {
                        Image(systemName: "diamond")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(HaloTokens.Color.ink2.color)
                            .frame(width: 16)
                            .accessibilityHidden(true)
                        line(decision)
                    }
                }
            }
        }
        if !content.actions.isEmpty {
            VStack(alignment: .leading, spacing: HaloTokens.Spacing.sm) {
                heading("Action items")
                ForEach(content.actions) { MeetingActionRow(action: $0, perform: perform, cite: cite) }
            }
        }
        if !content.suggestions.isEmpty {
            VStack(alignment: .leading, spacing: HaloTokens.Spacing.sm) {
                HStack(alignment: .firstTextBaseline, spacing: HaloTokens.Spacing.sm) {
                    heading("Suggested action items")
                    Spacer(minLength: HaloTokens.Spacing.sm)
                    if content.suggestions.count > 1 {
                        Button("Add All") { perform(.add(ids: content.suggestions.map(\.id))) }
                            .buttonStyle(HaloButtonStyle(.plain, size: .small))
                            .accessibilityLabel("Add all suggested action items")
                    }
                }
                nothing(MeetingSummaryViewState.suggestionsCaution)
                    .fixedSize(horizontal: false, vertical: true)
                ForEach(content.suggestions) { MeetingSuggestionRow(action: $0, perform: perform, cite: cite) }
            }
        }
        ForEach(content.topics) { topic in
            VStack(alignment: .leading, spacing: HaloTokens.Spacing.sm) {
                heading(topic.heading)
                ForEach(topic.lines) { line($0) }
            }
        }
        HallmarkView(text: content.hallmark)
    }

    private func heading(_ text: String) -> some View {
        Text(text)
            .haloTextStyle(HaloTokens.Typography.heading)
            .foregroundStyle(HaloTokens.Color.ink.color)
            .accessibilityAddTraits(.isHeader)
    }

    private func nothing(_ text: String) -> some View {
        Text(text)
            .haloTextStyle(HaloTokens.Typography.callout)
            .foregroundStyle(HaloTokens.Color.ink2.color)
    }

    private func line(_ line: MeetingSummaryLineState) -> some View {
        MeetingSummaryLineView(line: line, perform: perform, cite: cite)
            .contextMenu {
                Button("Remove") { perform(.remove(id: line.id)) }
            }
    }
}

/// One editable line and its citations. The words are a plain field: click to edit, Return or leaving it saves,
/// Escape puts the saved words back.
struct MeetingSummaryLineView: View {
    let line: MeetingSummaryLineState
    var dimmed = false
    /// False where the moments are listed with their words.
    var showsAnchors = true
    let perform: @MainActor @Sendable (MeetingSummaryAction) -> Void
    let cite: @MainActor (MeetingSummaryAnchor) -> Void
    @State private var draft = ""
    @FocusState private var editing: Bool

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: HaloTokens.Spacing.sm) {
            TextField("", text: $draft, axis: .vertical)
                .textFieldStyle(.plain)
                .haloTextStyle(
                    line.isReworded ? HaloTokens.Typography.readingHuman : HaloTokens.Typography.readingMachine
                )
                .foregroundStyle(dimmed ? HaloTokens.Color.ink2.color : HaloTokens.Color.ink.color)
                .focused($editing)
                .onSubmit(commit)
                .onExitCommand {
                    draft = line.text
                    editing = false
                }
                .onChange(of: editing) { _, now in if !now { commit() } }
                .onChange(of: line.text, initial: true) { _, text in if !editing { draft = text } }
                .accessibilityLabel(line.text)
                .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: HaloTokens.Spacing.sm) {
                ForEach(showsAnchors ? line.anchors : []) { MeetingAnchorButton(anchor: $0, cite: cite) }
            }
            .fixedSize()
        }
    }

    private func commit() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            draft = line.text
            return
        }
        if text != line.text { perform(.edit(id: line.id, text: text)) }
    }
}

/// The moment a line came from: it plays there and shows the words.
private struct MeetingAnchorButton: View {
    let anchor: MeetingSummaryAnchor
    let cite: @MainActor (MeetingSummaryAnchor) -> Void

    var body: some View {
        Button(anchor.time) { cite(anchor) }
            .buttonStyle(.plain)
            .haloTextStyle(HaloTokens.Typography.monoMeta)
            .foregroundStyle(anchor.isAvailable ? HaloTokens.Color.goldInk.color : HaloTokens.Color.ink3.color)
            .strikethrough(!anchor.isAvailable)
            .monospacedDigit()
            .disabled(!anchor.isAvailable)
            .help(anchor.help)
            .accessibilityLabel(anchor.accessibilityLabel)
    }
}

/// A task Halo found: its words, who and when if that was said, and the lines it came from, so the person can judge it
/// without leaving the page. Add takes it on, and so does changing it.
private struct MeetingSuggestionRow: View {
    let action: MeetingActionState
    let perform: @MainActor @Sendable (MeetingSummaryAction) -> Void
    let cite: @MainActor (MeetingSummaryAnchor) -> Void
    @State private var hovering = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: HaloTokens.Spacing.sm) {
            VStack(alignment: .leading, spacing: HaloTokens.Spacing.xs) {
                MeetingSummaryLineView(line: action.line, showsAnchors: false, perform: perform, cite: cite)
                MeetingActionChips(action: action, showsEmpty: false, perform: perform)
                ForEach(action.line.anchors) { anchor in
                    HStack(alignment: .firstTextBaseline, spacing: HaloTokens.Spacing.sm) {
                        MeetingAnchorButton(anchor: anchor, cite: cite)
                        Text(anchor.help)
                            .haloTextStyle(HaloTokens.Typography.caption)
                            .foregroundStyle(HaloTokens.Color.ink2.color)
                            .lineLimit(3)
                            .fixedSize(horizontal: false, vertical: true)
                            // The button beside it already reads these words.
                            .accessibilityHidden(true)
                    }
                }
            }
            Button("Add") { perform(.add(ids: [action.id])) }
                .accessibilityLabel("Add, \(action.line.text)")
            Button("Dismiss") { perform(.dismiss(id: action.id)) }
                .accessibilityLabel("Dismiss, \(action.line.text)")
        }
        .buttonStyle(HaloButtonStyle(.plain, size: .small))
        .padding(.horizontal, HaloTokens.Spacing.sm)
        .padding(.vertical, HaloTokens.Spacing.sm)
        .background(
            HaloTokens.Color.sidebarSelection.color.opacity(hovering ? AskWash.hover : 0),
            in: RoundedRectangle(cornerRadius: HaloTokens.Radius.lg)
        )
        // The words line up with the page's other text; the fill reaches past them.
        .padding(.horizontal, -HaloTokens.Spacing.sm)
        .onHover { hovering = $0 }
        .accessibilityElement(children: .contain)
    }
}

/// One action item: its checkbox, words, owner, date and citations. Shared by the Summary tab and Action items, so
/// both show and change the same thing.
struct MeetingActionRow: View {
    let action: MeetingActionState
    let perform: @MainActor @Sendable (MeetingSummaryAction) -> Void
    let cite: @MainActor (MeetingSummaryAnchor) -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: HaloTokens.Spacing.sm) {
            Toggle(
                action.line.text,
                isOn: Binding(
                    get: { action.status == .done },
                    set: { perform(.setStatus(id: action.id, $0 ? .done : .open)) })
            )
            .toggleStyle(.checkbox)
            .labelsHidden()
            .frame(width: 16)
            VStack(alignment: .leading, spacing: HaloTokens.Spacing.xs) {
                MeetingSummaryLineView(
                    line: action.line, dimmed: action.status == .done, perform: perform, cite: cite)
                MeetingActionChips(action: action, showsEmpty: true, perform: perform)
            }
        }
        .contextMenu {
            Picker(
                "Status",
                selection: Binding(
                    get: { action.status }, set: { perform(.setStatus(id: action.id, $0)) })
            ) {
                ForEach(MeetingActionStatus.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .pickerStyle(.inline)
            Divider()
            Button("Remove") { perform(.remove(id: action.id)) }
        }
        .accessibilityElement(children: .contain)
    }
}

/// Who has an action item and when it is due, each with its editor.
private struct MeetingActionChips: View {
    private enum Editor { case owner, due }

    let action: MeetingActionState
    /// "No owner" and "No date" too.
    let showsEmpty: Bool
    let perform: @MainActor @Sendable (MeetingSummaryAction) -> Void
    @State private var editor: Editor?

    var body: some View {
        if showsEmpty || action.owner != nil || action.dueLabel() != nil {
            FlowRow(spacing: HaloTokens.Spacing.xs) {
                if action.status == .waiting { Chip(title: MeetingActionStatus.waiting.title, isSet: true) }
                if showsEmpty || action.owner != nil {
                    Button {
                        editor = .owner
                    } label: {
                        Chip(title: action.owner ?? "No owner", isSet: action.owner != nil)
                    }
                    .accessibilityLabel(action.owner.map { "Owner, \($0)" } ?? "No owner")
                    .popover(isPresented: shows(.owner), arrowEdge: .bottom) {
                        OwnerEditor(owner: action.owner ?? "") { owner in
                            editor = nil
                            perform(.setOwner(id: action.id, owner))
                        }
                    }
                }
                if showsEmpty || action.dueLabel() != nil {
                    Button {
                        editor = .due
                    } label: {
                        Chip(title: action.dueLabel() ?? "No date", isSet: action.dueLabel() != nil)
                    }
                    .help(action.duePhrase.map { "Said: \u{201C}\($0)\u{201D}" } ?? "")
                    .accessibilityLabel(action.dueLabel().map { "Due, \($0)" } ?? "No date")
                    .popover(isPresented: shows(.due), arrowEdge: .bottom) {
                        DueEditor(
                            date: MeetingActionState.date(action.dueDay) ?? Date(), hasDate: action.dueLabel() != nil
                        ) { date in
                            editor = nil
                            perform(.setDueDay(id: action.id, date.map(MeetingActionState.day)))
                        }
                    }
                }
            }
            .buttonStyle(.plain)
        }
    }

    private func shows(_ which: Editor) -> Binding<Bool> {
        Binding(get: { editor == which }, set: { if !$0, editor == which { editor = nil } })
    }
}

private struct Chip: View {
    let title: String
    let isSet: Bool

    var body: some View {
        Text(title)
            .haloTextStyle(HaloTokens.Typography.caption)
            .foregroundStyle(isSet ? HaloTokens.Color.ink.color : HaloTokens.Color.ink2.color)
            .lineLimit(1)
            .padding(.horizontal, HaloTokens.Spacing.sm)
            .padding(.vertical, HaloTokens.Spacing.xxs)
            .background(HaloTokens.Color.sunken.color, in: RoundedRectangle(cornerRadius: HaloTokens.Radius.sm))
            .contentShape(Rectangle())
    }
}

private struct OwnerEditor: View {
    @State var owner: String
    let finish: @MainActor (String?) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: HaloTokens.Spacing.md) {
            TextField("Who will do it", text: $owner)
                .textFieldStyle(.roundedBorder)
                .onSubmit(save)
            HStack(spacing: HaloTokens.Spacing.sm) {
                Button("No Owner") { finish(nil) }
                    .buttonStyle(HaloButtonStyle(.secondary, size: .small))
                Spacer()
                Button("Save", action: save)
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(HaloButtonStyle(.primary, size: .small))
            }
        }
        .frame(width: 220)
        .padding(HaloTokens.Spacing.lg)
    }

    private func save() {
        let name = owner.trimmingCharacters(in: .whitespacesAndNewlines)
        finish(name.isEmpty ? nil : name)
    }
}

private struct DueEditor: View {
    @State var date: Date
    let hasDate: Bool
    let finish: @MainActor (Date?) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: HaloTokens.Spacing.md) {
            DatePicker("Due", selection: $date, displayedComponents: .date)
                .datePickerStyle(.graphical)
                .labelsHidden()
            HStack(spacing: HaloTokens.Spacing.sm) {
                Button("No Date") { finish(nil) }
                    .buttonStyle(HaloButtonStyle(.secondary, size: .small))
                    .disabled(!hasDate)
                Spacer()
                Button("Save") { finish(date) }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(HaloButtonStyle(.primary, size: .small))
            }
        }
        .fixedSize()
        .padding(HaloTokens.Spacing.lg)
    }
}
