import HaloCore
import SwiftUI

/// Remember… (add-agent-memory D4): the words that Memory would keep, for the owner to change, with Cancel and Save.
/// Its field is the composer's, so it knows which of the words were typed, dictated or pasted.
public struct MemoryEditorSheet: View {
    let caption: String
    /// Says why nothing was saved, or nil when it was.
    let save: @MainActor (AskInput) async -> String?
    let close: @MainActor () -> Void
    @State private var text: String
    @State private var origins: [AskInputSpan]
    @State private var problem: String?
    @State private var isSaving = false

    public init(
        input: AskInput, caption: String, problem: String? = nil,
        save: @escaping @MainActor (AskInput) async -> String?,
        close: @escaping @MainActor () -> Void
    ) {
        self.caption = caption
        self.save = save
        self.close = close
        _text = State(initialValue: input.text)
        _origins = State(initialValue: input.origins)
        _problem = State(initialValue: problem)
    }

    private var isEmpty: Bool { text.allSatisfy(\.isWhitespace) }

    public var body: some View {
        VStack(alignment: .leading, spacing: HaloTokens.Spacing.lg) {
            Text("Remember")
                .haloTextStyle(HaloTokens.Typography.headline).foregroundStyle(HaloTokens.Color.ink.color)
                .accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading, spacing: HaloTokens.Spacing.sm) {
                AskComposerField(
                    text: $text, origins: $origins, placeholder: "One sentence for Halo to keep", maxLines: 8,
                    comparesUTF8Bytes: true, isLongPaste: { _ in false },
                    actions: .init(onReturn: commit, onCommandReturn: commit, onEscape: close)
                )
                .padding(HaloTokens.Spacing.sm)
                .background(
                    HaloTokens.Color.surface.color, in: RoundedRectangle(cornerRadius: HaloTokens.Radius.md))
                Text(problem ?? caption)
                    .haloTextStyle(HaloTokens.Typography.caption)
                    .foregroundStyle(HaloTokens.Color.ink2.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: HaloTokens.Spacing.sm) {
                Spacer()
                Button("Cancel", action: close)
                    .buttonStyle(HaloButtonStyle(.secondary)).keyboardShortcut(.cancelAction)
                Button("Save", action: commit)
                    .buttonStyle(HaloButtonStyle(.primary)).keyboardShortcut(.defaultAction).disabled(
                        isEmpty || isSaving)
            }
        }
        .padding(HaloTokens.Layout.contentInset)
        .frame(width: 520)
        .background(HaloTokens.Color.ground.color)
    }

    private func commit() {
        guard !isEmpty, !isSaving else { return }
        isSaving = true
        let input = AskInput(text, origins: origins)
        Task {
            problem = await save(input)
            isSaving = false
            if let problem {
                AccessibilityNotification.Announcement(problem).post()
            } else {
                close()
            }
        }
    }
}
