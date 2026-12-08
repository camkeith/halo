import SwiftUI

/// The Pasted text editor's values (composer spec R2.7): a copy of the card's text, the "This is my own writing"
/// choice (off), the live count and whether Done can finish. Done replaces only the draft card's in-memory text.
public struct PastedTextEditorState: Equatable, Sendable {
    public var text: String
    public var ownWriting: Bool
    public var locale: Locale

    public static let intro = "Edit what Halo reads. Halo asks before acting on instructions in pasted text."
    public static let ownWritingTitle = "This is my own writing"
    public static let emptyHelp = "There is no text to send. Use Remove to take this card away."

    public init(text: String, ownWriting: Bool = false, locale: Locale = .autoupdatingCurrent) {
        self.text = text
        self.ownWriting = ownWriting
        self.locale = locale
    }

    public var wordCount: Int { text.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).count }

    /// "214 words · 1,665 characters".
    public var countLine: String {
        let words = wordCount
        let characters = text.count
        let wordText = words.formatted(.number.locale(locale))
        let characterText = characters.formatted(.number.locale(locale))
        return
            "\(wordText) \(words == 1 ? "word" : "words") · \(characterText) \(characters == 1 ? "character" : "characters")"
    }

    /// An empty pasted card can never be sent, so Done waits for text.
    public var canFinish: Bool { !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    public var doneHelp: String { canFinish ? "Done (⌘Return)" : Self.emptyHelp }
}

public struct PastedTextEditorActions {
    public var done: @MainActor (_ text: String, _ ownWriting: Bool) -> Void
    public var cancel: @MainActor () -> Void
    public var remove: @MainActor () -> Void

    public init(
        done: @escaping @MainActor (String, Bool) -> Void, cancel: @escaping @MainActor () -> Void,
        remove: @escaping @MainActor () -> Void
    ) {
        self.done = done
        self.cancel = cancel
        self.remove = remove
    }
}

/// The sheet: the intro line, the editable text, the live count, the own-writing checkbox, and Remove, Cancel and
/// Done (⌘Return).
public struct PastedTextEditor: View {
    @State private var state: PastedTextEditorState
    let actions: PastedTextEditorActions

    public init(state: PastedTextEditorState, actions: PastedTextEditorActions) {
        _state = State(initialValue: state)
        self.actions = actions
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Pasted text")
                .haloTextStyle(HaloTokens.Typography.titlePane)
                .foregroundStyle(HaloTokens.Color.ink.color)
            Text(PastedTextEditorState.intro)
                .haloTextStyle(HaloTokens.Typography.callout)
                .foregroundStyle(HaloTokens.Color.ink2.color)
                .fixedSize(horizontal: false, vertical: true)
            TextEditor(text: $state.text)
                .font(HaloFonts.font(HaloTokens.Typography.readingHuman))
                .foregroundStyle(HaloTokens.Color.ink.color)
                .scrollContentBackground(.hidden)
                .padding(8)
                .background(
                    RoundedRectangle(cornerRadius: HaloTokens.Radius.lg).fill(HaloTokens.Color.surface.color)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: HaloTokens.Radius.lg).strokeBorder(HaloTokens.Color.rule.color)
                )
                .frame(minHeight: 200)
                .accessibilityLabel("Pasted text")
            HStack {
                Toggle(PastedTextEditorState.ownWritingTitle, isOn: $state.ownWriting)
                    .toggleStyle(.checkbox)
                Spacer(minLength: 16)
                Text(state.countLine)
                    .haloTextStyle(HaloTokens.Typography.monoMeta)
                    .foregroundStyle(HaloTokens.Color.ink3.color)
                    .fixedSize()
            }
            HStack(spacing: 8) {
                Button("Remove", action: actions.remove)
                    .buttonStyle(HaloButtonStyle(.secondary))
                Spacer(minLength: 16)
                Button("Cancel", action: actions.cancel)
                    .buttonStyle(HaloButtonStyle(.secondary))
                    .keyboardShortcut(.cancelAction)
                Button("Done") { actions.done(state.text, state.ownWriting) }
                    .buttonStyle(HaloButtonStyle(.primary))
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(!state.canFinish)
                    .help(state.doneHelp)
            }
        }
        .padding(HaloTokens.Spacing.xl2)
        .frame(width: 520)
        .frame(minHeight: 400)
        .background(HaloTokens.Color.ground.color)
    }
}
