import HaloCore
import SwiftUI

/// What Save led to (add-agent-memory D3, D7).
public enum MemorySaveStep: Equatable, Sendable {
    case saved
    /// Why nothing was saved.
    case problem(String)
    /// New words for a memory: did this change, or was it wrong?
    case asksChange
    /// Saved, and this older memory says almost the same.
    case asksReplace(String)
}

/// The owner's answer about new words.
public enum MemoryChange: Equatable, Sendable {
    /// True from this day on. Nil is "I don't know when".
    case changed(Date?)
    case wrong
}

/// Remember…, New Memory and Edit… (D4, D7): the words that Memory would keep, for the owner to change, with Cancel and
/// Save, and then at most one question about them. Its field is the composer's, so it knows which of the words were
/// typed, dictated or pasted.
public struct MemoryEditorSheet: View {
    public typealias Kind = AskMemoryCard.Kind

    let title: String
    let caption: String
    /// Why Save is the owner's choice for these words, read again as they change (D2), or nil.
    let reason: @MainActor (AskInput) -> String?
    let save: @MainActor (AskInput, Kind?) async -> MemorySaveStep
    /// Says why nothing was changed, or nil when it was.
    let change: @MainActor (AskInput, Kind?, MemoryChange) async -> String?
    let replace: @MainActor () async -> Void
    let keepBoth: @MainActor () async -> Void
    let close: @MainActor () -> Void
    @State private var text: String
    @State private var origins: [AskInputSpan]
    @State private var kind: Kind?
    @State private var step: MemorySaveStep?
    @State private var isBusy = false
    /// The answer about new words. Nil until the owner picks one, so Return cannot give it.
    @State private var isWrong: Bool?
    @State private var day = Date()
    @State private var knowsDay = true

    /// `kind` is nil when the owner has no choice. `step` and `isWrong` open the sheet on that step, for fixtures.
    public init(
        title: String = "Remember", input: AskInput, caption: String,
        reason: @escaping @MainActor (AskInput) -> String? = { _ in nil }, kind: Kind? = nil,
        step: MemorySaveStep? = nil, isWrong: Bool? = nil,
        save: @escaping @MainActor (AskInput, Kind?) async -> MemorySaveStep,
        change: @escaping @MainActor (AskInput, Kind?, MemoryChange) async -> String? = { _, _, _ in nil },
        replace: @escaping @MainActor () async -> Void = {},
        keepBoth: @escaping @MainActor () async -> Void = {},
        close: @escaping @MainActor () -> Void
    ) {
        self.title = title
        self.caption = caption
        self.reason = reason
        self.save = save
        self.change = change
        self.replace = replace
        self.keepBoth = keepBoth
        self.close = close
        _text = State(initialValue: input.text)
        _origins = State(initialValue: input.origins)
        _kind = State(initialValue: kind)
        _step = State(initialValue: step)
        _isWrong = State(initialValue: isWrong)
    }

    private var isEmpty: Bool { text.allSatisfy(\.isWhitespace) }
    private var input: AskInput { AskInput(text, origins: origins) }

    private var problem: String? {
        if case .problem(let problem) = step { problem } else { nil }
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: HaloTokens.Spacing.lg) {
            switch step {
            case nil, .saved, .problem: words
            case .asksChange: changeQuestion
            case .asksReplace(let old): replaceQuestion(old)
            }
        }
        .disabled(isBusy)
        .interactiveDismissDisabled(isBusy)
        .padding(HaloTokens.Layout.contentInset)
        .frame(width: 520)
        .background(HaloTokens.Color.ground.color)
    }

    // MARK: The words

    @ViewBuilder private var words: some View {
        heading(title)
        VStack(alignment: .leading, spacing: HaloTokens.Spacing.sm) {
            AskComposerField(
                text: $text, origins: $origins, placeholder: "One sentence for Halo to keep", maxLines: 8,
                comparesUTF8Bytes: true, isLongPaste: { _ in false },
                actions: .init(onReturn: commit, onCommandReturn: commit, onEscape: close)
            )
            .padding(HaloTokens.Spacing.sm)
            .background(
                HaloTokens.Color.surface.color, in: RoundedRectangle(cornerRadius: HaloTokens.Radius.md))
            if let kind {
                Picker("Save as", selection: Binding(get: { kind }, set: { self.kind = $0 })) {
                    ForEach(Kind.allCases, id: \.self) { Text($0.rawValue) }
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
            }
            MemorySheetCaption(text: problem ?? caption)
            if let why = reason(input) { MemorySheetCaption(text: why) }
        }
        HStack(spacing: HaloTokens.Spacing.sm) {
            Spacer()
            Button("Cancel", action: close)
                .buttonStyle(HaloButtonStyle(.secondary)).keyboardShortcut(.cancelAction)
            Button("Save", action: commit)
                .buttonStyle(HaloButtonStyle(.primary)).keyboardShortcut(.defaultAction).disabled(isEmpty || isBusy)
        }
    }

    private func commit() {
        guard !isEmpty, !isBusy else { return }
        run { await save(input, kind) }
    }

    // MARK: Did this change, or was it wrong?

    @ViewBuilder private var changeQuestion: some View {
        heading("Did this change, or was it wrong?")
        Picker("Did this change, or was it wrong?", selection: $isWrong) {
            Text("It changed. Halo keeps the old sentence with its dates.").tag(Bool?.some(false))
            Text("It was wrong. Halo stops using the old sentence.").tag(Bool?.some(true))
        }
        .pickerStyle(.radioGroup).labelsHidden()
        if isWrong == false { MemoryDayField(label: "True since", day: $day, knowsDay: $knowsDay) }
        HStack(spacing: HaloTokens.Spacing.sm) {
            Spacer()
            Button("Back") { step = nil }
                .buttonStyle(HaloButtonStyle(.secondary)).keyboardShortcut(.cancelAction)
            Button("Save") {
                guard let isWrong else { return }
                let answer = isWrong ? MemoryChange.wrong : .changed(knowsDay ? day : nil)
                run { await change(input, kind, answer).map(MemorySaveStep.problem) ?? .saved }
            }
            .buttonStyle(HaloButtonStyle(.primary)).keyboardShortcut(.defaultAction)
            .disabled(isWrong == nil || isWrong == false && knowsDay && MemoryDayField.isFuture(day))
        }
    }

    // MARK: Replace or keep both

    @ViewBuilder private func replaceQuestion(_ old: String) -> some View {
        heading("Saved. Does it replace this one?")
        Text(verbatim: old)
            .haloTextStyle(HaloTokens.Typography.readingHuman)
            .foregroundStyle(HaloTokens.Color.ink.color)
            .fixedSize(horizontal: false, vertical: true)
            .padding(HaloTokens.Spacing.md)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(HaloTokens.Color.surface.color, in: RoundedRectangle(cornerRadius: HaloTokens.Radius.xl))
        MemorySheetCaption(
            text: "Replace ends the old one and keeps it with its dates. Until you choose, both are true.")
        HStack(spacing: HaloTokens.Spacing.sm) {
            Spacer()
            Button("Keep Both") { answer(keepBoth) }
                .buttonStyle(HaloButtonStyle(.secondary)).keyboardShortcut(.cancelAction)
            // Not the default button: the Return that saved may be pressed twice, and nobody has read this yet.
            Button("Replace") { answer(replace) }
                .buttonStyle(HaloButtonStyle(.primary))
        }
    }

    private func answer(_ choice: @escaping @MainActor () async -> Void) {
        run {
            await choice()
            return .saved
        }
    }

    private func run(_ work: @escaping @MainActor () async -> MemorySaveStep) {
        isBusy = true
        Task {
            let next = await work()
            isBusy = false
            step = next
            switch next {
            case .saved: close()
            case .problem(let problem): AccessibilityNotification.Announcement(problem).post()
            case .asksChange: isWrong = nil
            case .asksReplace: break
            }
        }
    }

    private func heading(_ text: String) -> some View {
        Text(text)
            .haloTextStyle(HaloTokens.Typography.headline).foregroundStyle(HaloTokens.Color.ink.color)
            .accessibilityAddTraits(.isHeader)
    }
}

/// No Longer True… (D7): the day the sentence stopped being true.
public struct MemoryEndSheet: View {
    let words: String
    /// Says why nothing was changed, or nil when it was. A nil day is "I don't know when".
    let save: @MainActor (Date?) async -> String?
    let close: @MainActor () -> Void
    @State private var day = Date()
    @State private var knowsDay = true
    @State private var isBusy = false
    @State private var problem: String?

    public init(
        words: String, problem: String? = nil, save: @escaping @MainActor (Date?) async -> String?,
        close: @escaping @MainActor () -> Void
    ) {
        self.words = words
        self.save = save
        self.close = close
        _problem = State(initialValue: problem)
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: HaloTokens.Spacing.lg) {
            VStack(alignment: .leading, spacing: HaloTokens.Spacing.sm) {
                Text("When did this stop being true?")
                    .haloTextStyle(HaloTokens.Typography.headline).foregroundStyle(HaloTokens.Color.ink.color)
                    .accessibilityAddTraits(.isHeader)
                Text(verbatim: words)
                    .haloTextStyle(HaloTokens.Typography.readingHuman).foregroundStyle(HaloTokens.Color.ink.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
            MemoryDayField(label: "Not true since", day: $day, knowsDay: $knowsDay)
            MemorySheetCaption(
                text: problem ?? "Halo keeps it with its dates and answers with it only when you ask about the past.")
            HStack(spacing: HaloTokens.Spacing.sm) {
                Spacer()
                Button("Cancel", action: close)
                    .buttonStyle(HaloButtonStyle(.secondary)).keyboardShortcut(.cancelAction)
                Button("Save", action: commit)
                    .buttonStyle(HaloButtonStyle(.primary)).keyboardShortcut(.defaultAction)
                    .disabled(knowsDay && MemoryDayField.isFuture(day))
            }
        }
        .disabled(isBusy)
        .interactiveDismissDisabled(isBusy)
        .padding(HaloTokens.Layout.contentInset)
        .frame(width: 520)
        .background(HaloTokens.Color.ground.color)
    }

    private func commit() {
        guard !isBusy else { return }
        isBusy = true
        Task {
            problem = await save(knowsDay ? day : nil)
            isBusy = false
            if let problem { AccessibilityNotification.Announcement(problem).post() } else { close() }
        }
    }
}

/// A day up to today, or "I don't know when".
struct MemoryDayField: View {
    let label: String
    @Binding var day: Date
    @Binding var knowsDay: Bool

    static func isFuture(_ day: Date, now: Date = Date(), calendar: Calendar = .current) -> Bool {
        calendar.startOfDay(for: day) > calendar.startOfDay(for: now)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: HaloTokens.Spacing.sm) {
            if knowsDay {
                HStack(alignment: .firstTextBaseline, spacing: HaloTokens.Spacing.sm) {
                    Text(label).haloTextStyle(HaloTokens.Typography.body)
                        .foregroundStyle(HaloTokens.Color.ink.color)
                    DateField(
                        label, selection: $day, mode: .date, preference: .recent, isInvalid: Self.isFuture(day),
                        registersUndo: false)
                }
                if Self.isFuture(day) {
                    MemorySheetCaption(text: "Choose today or an earlier day.")
                }
            }
            Toggle("I don’t know when", isOn: Binding(get: { !knowsDay }, set: { knowsDay = !$0 }))
                .toggleStyle(.haloCheckbox)
        }
    }
}

struct MemorySheetCaption: View {
    let text: String

    var body: some View {
        Text(verbatim: text)
            .haloTextStyle(HaloTokens.Typography.caption)
            .foregroundStyle(HaloTokens.Color.ink2.color)
            .fixedSize(horizontal: false, vertical: true)
    }
}
