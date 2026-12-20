import SwiftUI

/// Something else that a deletion takes, which the owner can keep: "2 memories came only from this call" with a ticked
/// "Delete them too" (add-agent-memory D6).
public struct DeletionExtra: Sendable {
    public struct Line: Equatable, Sendable {
        public let text: String
        public let box: String

        public init(text: String, box: String) {
            self.text = text
            self.box = box
        }
    }

    /// Read when the question opens. Nil when nothing else goes.
    public let load: @MainActor () async -> Line?
    /// Runs before the deletion when the box is not ticked. False stops the deletion.
    public let keep: @MainActor () async -> Bool

    public init(load: @escaping @MainActor () async -> Line?, keep: @escaping @MainActor () async -> Bool) {
        self.load = load
        self.keep = keep
    }
}

/// A focused sheet for confirmations that use Halo's destructive button colors.
public struct HaloDestructiveConfirmation: View {
    let title: String
    var message: String? = nil
    let confirmTitle: String
    let cancel: @MainActor () -> Void
    let confirm: @MainActor () -> Void
    /// A choice that can be undone (Move to Trash), drawn as the primary button; the destructive one moves to the
    /// leading edge, away from it.
    var alternative: (title: String, action: @MainActor () -> Void)? = nil
    let extra: DeletionExtra?

    public init(
        title: String, message: String? = nil, confirmTitle: String,
        cancel: @escaping @MainActor () -> Void, confirm: @escaping @MainActor () -> Void,
        alternative: (title: String, action: @MainActor () -> Void)? = nil, extra: DeletionExtra? = nil
    ) {
        self.title = title
        self.message = message
        self.confirmTitle = confirmTitle
        self.cancel = cancel
        self.confirm = confirm
        self.alternative = alternative
        self.extra = extra
        _isReading = State(initialValue: extra != nil)
    }

    @FocusState private var cancelFocused: Bool
    @State private var handled = false
    @State private var isReading: Bool
    @State private var line: DeletionExtra.Line?
    @State private var takesExtra = true
    @State private var keepFailed = false

    public var body: some View {
        VStack(alignment: .leading, spacing: HaloTokens.Spacing.md) {
            Text(title)
                .haloTextStyle(HaloTokens.Typography.titlePane)
                .foregroundStyle(HaloTokens.Color.ink.color)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            if let message {
                Text(message)
                    .haloTextStyle(HaloTokens.Typography.body)
                    .foregroundStyle(HaloTokens.Color.ink.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let line {
                VStack(alignment: .leading, spacing: HaloTokens.Spacing.xs) {
                    Text(verbatim: line.text)
                        .haloTextStyle(HaloTokens.Typography.body)
                        .fixedSize(horizontal: false, vertical: true)
                    Toggle(line.box, isOn: $takesExtra).toggleStyle(.haloCheckbox)
                    if keepFailed {
                        Text("Nothing was deleted. Halo could not keep them. Try again.")
                            .haloTextStyle(HaloTokens.Typography.body)
                    }
                }
                .foregroundStyle(HaloTokens.Color.ink.color)
            }
            HStack(spacing: HaloTokens.Spacing.sm) {
                if alternative != nil { destructive }
                Spacer()
                Button("Cancel", role: .cancel) { handle(cancel) }
                    .keyboardShortcut(.cancelAction)
                    .buttonStyle(HaloButtonStyle(.secondary))
                    .focused($cancelFocused)
                if let alternative {
                    Button(alternative.title) { delete(alternative.action) }
                        .buttonStyle(HaloButtonStyle(.primary))
                        .disabled(isReading)
                } else {
                    destructive
                }
            }
        }
        .defaultFocus($cancelFocused, true)
        .disabled(handled)
        .interactiveDismissDisabled(handled)
        .task {
            guard let extra, isReading else { return }
            line = await extra.load()
            isReading = false
        }
        .frame(width: alternative == nil ? 320 : 400)
        .padding(HaloTokens.Spacing.xl2)
        .background(HaloTokens.Color.ground.color, ignoresSafeAreaEdges: .all)
    }

    private var destructive: some View {
        Button(confirmTitle, role: .destructive) { delete(confirm) }
            .buttonStyle(HaloButtonStyle(.destructive))
            // The question is not complete before it says what else goes.
            .disabled(isReading)
    }

    /// Now or through Trash: an unticked box keeps the rest first.
    private func delete(_ action: @escaping @MainActor () -> Void) {
        guard let extra, line != nil, !takesExtra else { return handle(action) }
        guard !handled else { return }
        handled = true
        Task {
            if await extra.keep() { return action() }
            keepFailed = true
            handled = false
        }
    }

    private func handle(_ action: @MainActor () -> Void) {
        guard !handled else { return }
        handled = true
        action()
    }
}
