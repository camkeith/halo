import AppKit
import HaloData
import HaloUI
import Observation
import SwiftUI

/// The app's cached recovery state and shared presentation for the Notes write gate (add-notes-vault D5).
@MainActor @Observable
final class VaultRecovery {
    fileprivate let store: LocalStore
    private(set) var status: VaultRecoveryStatus?
    var canWriteNotes: Bool { status == .confirmed }

    @ObservationIgnored private var verification: Task<Bool, Never>?

    #if DEBUG
        /// Only `LibraryFixtures.openLockedVault` sets this, for the `library-vault-locked` snapshot entry. It
        /// never changes a shipping sheet: `make snapshots` is Debug and its fixture holds no recovery material.
        static var allowsSnapshotCapture = false
    #endif

    init(store: LocalStore) {
        self.store = store
    }

    func refresh() async {
        status = try? await store.vaultRecoveryStatus()
    }

    /// Callers share one sheet and should perform their own follow-up only if recovery succeeds.
    func verify(in parent: NSWindow, locked: Bool = false) async -> Bool {
        guard !Task.isCancelled else { return false }
        if let verification { return await verification.value && !Task.isCancelled }
        let verification = Task { await present(in: parent, locked: locked) }
        self.verification = verification
        defer { self.verification = nil }
        return await verification.value && !Task.isCancelled
    }

    private func present(in parent: NSWindow, locked: Bool) async -> Bool {
        await refresh()
        if canWriteNotes { return true }
        // The sheet that led here may still be leaving, and a window shows one sheet at a time.
        for _ in 0..<80 where parent.attachedSheet != nil { try? await Task.sleep(for: .milliseconds(25)) }
        guard parent.isVisible, parent.attachedSheet == nil, locked || status != .locked else { return false }

        let sheet = NSWindow(
            contentRect: NSRect(origin: .zero, size: VaultRecoverySheet.size),
            styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
        let unlock = locked && (status == .locked || status == nil)
        sheet.title = unlock ? "Enter Recovery Key" : "Verify Recovery Key"
        sheet.titleVisibility = .hidden
        sheet.titlebarAppearsTransparent = true
        sheet.isRestorable = false
        sheet.isReleasedWhenClosed = false
        // A recovery key is never in a screen capture, so the live sheet is not shareable. ScreenCaptureKit still
        // lists such a window for its own process and then leaves it out of the image without an error, so a snapshot
        // would show the library with no sheet. The Debug fixture's sheet, an empty form over a store that was never
        // opened, is shareable instead, as the floating bar's and the notch's fixtures are.
        #if DEBUG
            sheet.sharingType = Self.allowsSnapshotCapture ? .readOnly : .none
        #else
            sheet.sharingType = .none
        #endif
        let root = VaultRecoverySheet(recovery: self, locked: unlock) { [weak parent, weak sheet] verified in
            guard let parent, let sheet, sheet.sheetParent === parent else { return }
            parent.endSheet(sheet, returnCode: verified ? .OK : .cancel)
        }
        let host = NSHostingController(rootView: root)
        host.sizingOptions = []
        sheet.contentViewController = host
        // The window took the size of a controller that has none yet, and opened 0 by 1 pt: nobody could see the form,
        // and it held the window behind it.
        sheet.setContentSize(VaultRecoverySheet.size)
        return await parent.beginSheet(sheet) == .OK
    }
}

private struct VaultRecoverySheet: View {
    static let size = NSSize(width: 520, height: 280)

    let recovery: VaultRecovery
    let locked: Bool
    let finish: @MainActor (Bool) -> Void

    private enum Step {
        case loading
        case save(String)
        case enter, reissue
    }

    @State private var step = Step.loading
    @State private var enteredKey = ""
    @State private var message: String?
    @State private var operation: Task<Void, Never>?
    @FocusState private var keyFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: HaloTokens.Spacing.md) {
            Text(title)
                .haloTextStyle(HaloTokens.Typography.headline)
                .foregroundStyle(HaloTokens.Color.ink.color)
                .accessibilityAddTraits(.isHeader)
            form
            if let message {
                Text(message)
                    .haloTextStyle(HaloTokens.Typography.body)
                    .foregroundStyle(HaloTokens.Color.error.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            buttons
        }
        .padding(HaloTokens.Spacing.xl2)
        .frame(width: Self.size.width, height: Self.size.height, alignment: .topLeading)
        .background(HaloTokens.Color.surface.color, ignoresSafeAreaEdges: .all)
        .task { await showPendingKey() }
        .onDisappear {
            operation?.cancel()
            enteredKey = ""
            step = .loading
        }
    }

    private var title: String {
        switch step {
        case .save: "Save Your Recovery Key"
        case .reissue: "Create a New Recovery Key?"
        case .enter, .loading: locked ? "Enter Recovery Key" : "Verify Your Recovery Key"
        }
    }

    @ViewBuilder private var form: some View {
        switch step {
        case .loading:
            ProgressView().controlSize(.small)
        case .save(let key):
            instructions(
                "Write down this key and keep it somewhere safe. You’ll need it to recover your encrypted library.")
            Text(verbatim: key)
                .haloTextStyle(HaloTokens.Typography.monoCode)
                .foregroundStyle(HaloTokens.Color.ink.color)
                .textSelection(.disabled)
                .padding(HaloTokens.Spacing.md)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(HaloTokens.Color.sunken.color, in: RoundedRectangle(cornerRadius: HaloTokens.Radius.md))
        case .enter:
            instructions(
                locked
                    ? "Enter the saved key for this library to unlock it."
                    : "Enter your recovery key exactly as you saved it, including the hyphens.")
            SecureField("Recovery key", text: $enteredKey)
                .textFieldStyle(.roundedBorder)
                .disableAutocorrection(true)
                .focused($keyFocused)
                .onAppear { keyFocused = true }
                .disabled(operation != nil)
        case .reissue:
            instructions(
                "Create a new key if you no longer have the key for this library. Older backups still need their original recovery key."
            )
        }
    }

    private func instructions(_ content: String) -> some View {
        Text(content)
            .haloTextStyle(HaloTokens.Typography.body)
            .foregroundStyle(HaloTokens.Color.ink.color)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var buttons: some View {
        HStack(spacing: HaloTokens.Spacing.sm) {
            if case .enter = step, !locked {
                switch recovery.status {
                case .unconfirmedWithPendingKey:
                    Button("Show Key Again") { perform(showPendingKey) }
                        .buttonStyle(HaloButtonStyle(.plain))
                case .unconfirmedWithoutPendingKey:
                    Button("Create New Key…") {
                        enteredKey = ""
                        message = nil
                        step = .reissue
                    }
                    .buttonStyle(HaloButtonStyle(.plain))
                default:
                    EmptyView()
                }
            }
            Spacer()
            Button("Cancel") { finish(false) }
                .keyboardShortcut(.cancelAction)
                .buttonStyle(HaloButtonStyle(.secondary))
            switch step {
            case .loading:
                EmptyView()
            case .save:
                Button("I Saved It") { step = .enter }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(HaloButtonStyle(.primary))
            case .enter:
                Button(locked ? "Unlock Library" : "Verify Key") { perform(submit) }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(HaloButtonStyle(.primary))
                    .disabled(enteredKey.isEmpty)
            case .reissue:
                Button("Back") { step = .enter }
                    .buttonStyle(HaloButtonStyle(.secondary))
                Button("Create New Key") { perform(reissue) }
                    .buttonStyle(HaloButtonStyle(.primary))
            }
        }
        .disabled(operation != nil)
    }

    private func perform(_ work: @escaping @MainActor () async -> Void) {
        guard operation == nil else { return }
        message = nil
        operation = Task {
            defer { operation = nil }
            await work()
        }
    }

    private func showPendingKey() async {
        guard !locked, recovery.status == .unconfirmedWithPendingKey else {
            step = .enter
            return
        }
        do {
            let key = try await recovery.store.pendingVaultRecoveryKey()
            guard !Task.isCancelled else { return }
            if let key {
                step = .save(key)
                return
            }
            await recovery.refresh()
        } catch {
            await recovery.refresh()
            if !Task.isCancelled { message = "Halo couldn’t show the recovery key. Try again or enter your saved key." }
        }
        if !Task.isCancelled { step = .enter }
    }

    private func submit() async {
        let key = enteredKey
        enteredKey = ""
        var failure: String?
        do {
            if locked {
                var secret = try RecoverySecret.decode(key)
                defer { secret.resetBytes(in: secret.startIndex..<secret.endIndex) }
                try await recovery.store.unlock(secret: secret)
            } else {
                try await recovery.store.confirmVaultRecovery(key: key)
            }
        } catch StoreError.wrongRecoverySecret, StoreError.wrongKey {
            failure = "This key couldn’t open the library. Check the letters, numbers and hyphens in your saved key."
        } catch {
            failure =
                locked ? "Halo couldn’t unlock the library. Try again." : "Halo couldn’t verify the key. Try again."
        }

        // Confirmation can commit even when pending-key retirement fails and is deferred until reopen.
        await recovery.refresh()
        guard !Task.isCancelled else { return }
        if recovery.canWriteNotes {
            finish(true)
        } else {
            message = failure ?? "Halo couldn’t check recovery confirmation. Try again."
            keyFocused = true
        }
    }

    private func reissue() async {
        do {
            let key = try await recovery.store.reissueVaultRecovery()
            await recovery.refresh()
            if !Task.isCancelled { step = .save(key) }
        } catch {
            await recovery.refresh()
            guard !Task.isCancelled else { return }
            step = .enter
            message = "Halo couldn’t create a new key. Try again or enter your saved key."
        }
    }
}
