import AppKit
import SwiftUI

/// Offsets have already been mapped into the displayed excerpt by the app.
public struct AskCitationWords: Equatable {
    public let before: String
    public let cited: String
    public let after: String

    public init(before: String = "", cited: String, after: String = "") {
        self.before = before
        self.cited = cited
        self.after = after
    }
}

public enum AskCitationInput: Equatable {
    /// A duration is supplied only for a playable dictation. The player plays that entire recording.
    case available(source: AskSourceInput, words: AskCitationWords, recordingDuration: String?)
    /// Carries no copied source data, even if a stale UI asks to present the source again after purging.
    case deleted(number: Int)

    var label: String {
        switch self {
        case .available(let source, _, _): source.label
        case .deleted(let number): "Source \(number)"
        }
    }
    var words: AskCitationWords? {
        if case .available(_, let words, _) = self { return words }
        return nil
    }
    var duration: String? {
        if case .available(_, _, let duration) = self { return duration }
        return nil
    }
}

public struct AskCitationPopover: View {
    let input: AskCitationInput
    let play: () -> Void
    let openInHalo: () -> Void
    let dismiss: () -> Void

    public init(
        input: AskCitationInput, play: @escaping () -> Void, openInHalo: @escaping () -> Void,
        dismiss: @escaping () -> Void
    ) {
        self.input = input
        self.play = play
        self.openInHalo = openInHalo
        self.dismiss = dismiss
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if case .available(let source, _, _) = input {
                HStack(alignment: .top) {
                    Image(systemName: source.symbol).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(source.title).font(.headline)
                        Text(source.time).haloTextStyle(HaloTokens.Typography.monoMeta)
                    }
                }
                if let words = input.words {
                    Text(highlight(words)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                }
                HStack {
                    if let duration = input.duration {
                        AskCitationButton(title: "Play", symbol: "play.fill", action: play)
                        Text(duration).haloTextStyle(HaloTokens.Typography.monoMeta)
                    }
                    Spacer()
                    AskCitationButton(title: "Open in Halo", action: openInHalo)
                }
            } else {
                Text("This source was deleted.")
            }
        }
        .padding(16).frame(width: 320, alignment: .leading)
        .accessibilityElement(children: .contain).accessibilityLabel(input.label)
        .onExitCommand(perform: dismiss)
    }

    func highlight(_ words: AskCitationWords) -> AttributedString {
        var marked = AttributedString(words.cited)
        marked.backgroundColor = HaloTokens.Color.goldWash.color
        return AttributedString(words.before) + marked + AttributedString(words.after)
    }
}

private struct AskCitationButton: NSViewRepresentable {
    let title: String
    var symbol: String? = nil
    let action: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSButton {
        let button = NSButton(title: title, target: context.coordinator, action: #selector(Coordinator.press))
        if let symbol {
            button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            button.imagePosition = .imageLeading
        }
        return button
    }

    func updateNSView(_ button: NSButton, context: Context) {
        context.coordinator.action = action
    }

    final class Coordinator: NSObject {
        var action: (() -> Void)?

        @objc func press() { action?() }
    }
}

/// The same native popover serves a superscript and a source card. AppKit keeps it on screen
/// and handles Tab, Shift-Tab, Return, Escape and outside clicks.
@MainActor public final class AskCitationPresenter: NSObject, NSPopoverDelegate {
    private let popover: NSPopover
    public override init() {
        popover = NSPopover()
        super.init()
    }
    init(popover: NSPopover) {
        self.popover = popover
        super.init()
    }
    private weak var anchor: NSView?
    private var restoreFocus = true
    private var presentationID: UUID?

    public func show(
        _ input: AskCitationInput, at anchor: NSView, play: @escaping () -> Void,
        openInHalo: @escaping () -> Void
    ) {
        guard anchor.window != nil else { return }
        if popover.isShown && self.anchor !== anchor {
            restoreFocus = false
            popover.close()
        }
        (self.anchor as? AskSourceButton)?.presenter = nil
        self.anchor = anchor
        (anchor as? AskSourceButton)?.presenter = self
        restoreFocus = true
        let presentationID = UUID()
        self.presentationID = presentationID
        let body = AskCitationPopover(
            input: input,
            play: { [weak self] in
                guard self?.presentationID == presentationID else { return }
                play()
            },
            openInHalo: { [weak self] in
                guard self?.presentationID == presentationID else { return }
                self?.restoreFocus = false
                self?.close()
                openInHalo()
            }, dismiss: { [weak self] in if self?.presentationID == presentationID { self?.close() } })
        popover.behavior = .transient
        popover.animates = false
        popover.delegate = self
        let controller = NSHostingController(rootView: body)
        popover.contentViewController = controller
        popover.contentSize = controller.view.fittingSize
        popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .maxY)
    }

    func invalidate(_ source: AskSourceButton) {
        guard anchor === source else { return }
        presentationID = nil
        restoreFocus = false
        popover.close()
    }

    public func close() { popover.performClose(nil) }

    public func popoverDidClose(_ notification: Notification) {
        presentationID = nil
        if restoreFocus, let sourceButton = anchor as? AskSourceButton {
            sourceButton.restoreAfterPreview()
        } else if restoreFocus, let anchor {
            anchor.window?.makeFirstResponder(anchor)
        }
        (anchor as? AskSourceButton)?.presenter = nil
        anchor = nil
        popover.contentViewController = nil
    }
}
