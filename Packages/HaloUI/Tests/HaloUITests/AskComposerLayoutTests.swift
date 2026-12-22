import AppKit
import SwiftUI
import Testing

@testable import HaloUI

/// The composer's layout stability (add-ask D11, composer spec R2.8): the controls keep their frames through every
/// state, the row stays one 80 pt row at narrow widths with no clipped label, the live capsule is a pill, and Send
/// and Stop are one element.
@Suite @MainActor struct AskComposerLayoutTests {
    static let controls = ["attach", "lookIn", "model", "mic", "send"]

    static func state(
        cards: [AskCardInput] = [], sendSlot: AskComposerState.SendSlot = .send, canSend: Bool = false,
        lookInLabel: String = "Everything", mic: AskComposerState.Mic = .idle,
        appearance: AskAppearance = AskAppearance()
    ) -> AskComposerState {
        AskComposerState(
            placeholder: "Ask about your dictations",
            shortPlaceholder: "Ask anything",
            cards: cards,
            lookIn: .init(
                label: lookInLabel, symbol: "square.stack", narrowed: lookInLabel != "Everything",
                menu: LookInMenuInput(sections: [])),
            model: .init(label: "Qwen3.6 35B", family: "Qwen3.6", tooltip: "Model (⇧⌘M)", items: []),
            sendSlot: sendSlot,
            canSend: canSend,
            mic: mic,
            micTooltip: "Dictate (hold Fn)",
            appearance: appearance
        )
    }

    static let pdf = AskCardInput(id: "pdf", kind: .file, name: "Q3 plan.pdf", typeName: "PDF", detail: "14 pages")
    static let image = AskCardInput(id: "img", kind: .image, name: "Whiteboard.png", typeName: "Image")

    /// A hosted composer at a width, laid out in an offscreen window; frames come from the composer's own reports,
    /// measured from the card's bottom-leading corner (y up), so cards and notices above the field never count.
    @MainActor final class Host {
        let window: NSWindow
        let view: NSHostingView<AskComposerView>
        private var text: String
        private var reported: [AskComposerControl: CGRect] = [:]

        init(state: AskComposerState, text: String = "", width: CGFloat) {
            self.text = text
            view = NSHostingView(
                rootView: AskComposerView(
                    text: .constant(text), state: state, actions: AskComposerActions(), isLongPaste: { _ in false }))
            window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: width + 80, height: 600), styleMask: [.borderless],
                backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            let container = NSView(frame: NSRect(x: 0, y: 0, width: width + 80, height: 600))
            window.contentView = container
            container.addSubview(view)
            set(state: state, width: width)
        }

        func set(state: AskComposerState, text: String? = nil, width: CGFloat) {
            if let text { self.text = text }
            view.rootView = AskComposerView(
                text: .constant(self.text), state: state, actions: AskComposerActions(), isLongPaste: { _ in false },
                onControlFrames: { [weak self] frames in self?.reported = frames })
            view.frame = NSRect(x: 40, y: 40, width: width, height: 400)
            view.layoutSubtreeIfNeeded()
            let height = view.fittingSize.height
            view.frame = NSRect(x: 40, y: 40, width: width, height: height)
            view.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
        }

        var cardHeight: CGFloat { reported[.card]?.height ?? 0 }

        /// Every control's frame from the card's bottom edge.
        func frames() -> [String: CGRect] {
            guard let card = reported[.card] else { return [:] }
            var result: [String: CGRect] = [:]
            for (control, frame) in reported where control != .card {
                result[control.rawValue] = CGRect(
                    x: frame.minX - card.minX, y: card.maxY - frame.maxY, width: frame.width, height: frame.height)
            }
            return result
        }

        deinit { MainActor.assumeIsolated { window.close() } }
    }

    private func controlFrames(_ host: Host) -> [String: CGRect] {
        host.frames().filter { Self.controls.contains($0.key) }
    }

    @Test func controlsKeepTheirFramesThroughEveryState() {
        let host = Host(state: Self.state(), width: 680)
        let empty = controlFrames(host)
        #expect(Set(empty.keys) == Set(Self.controls))

        host.set(state: Self.state(canSend: true), text: "What did I promise Dev?", width: 680)
        let typing = controlFrames(host)
        host.set(state: Self.state(cards: [Self.pdf, Self.image], canSend: true), width: 680)
        let cards = controlFrames(host)
        host.set(state: Self.state(sendSlot: .stop), text: "", width: 680)
        let streaming = controlFrames(host)
        host.set(state: Self.state(sendSlot: .send), width: 680)
        let stopped = controlFrames(host)

        // Measured from the composer's bottom edge, so cards above the field never move the row.
        for frames in [typing, cards, streaming, stopped] {
            for name in Self.controls {
                #expect(frames[name] == empty[name], "\(name) moved")
            }
        }
    }

    /// Look in rests on the soft fill while Ask searches only part of the library, as Web does while it is on.
    @Test func aNarrowedLookInRestsOnItsFill() throws {
        func fill(_ label: String) throws -> (chip: NSColor, card: NSColor) {
            let host = Host(state: Self.state(lookInLabel: label), width: 680)
            let frames = controlFrames(host)
            let chip = try #require(frames["lookIn"])
            let view = host.view
            let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: rep)
            let scale = CGFloat(rep.pixelsHigh) / view.bounds.height
            /// 4 pt above the control row's bottom edge at `x`: inside the capsule, clear of its glyph.
            func color(_ x: CGFloat) throws -> NSColor {
                try #require(
                    rep.colorAt(x: Int(x * scale), y: Int((view.bounds.height - chip.minY - 4) * scale)))
            }
            return (try color(chip.midX), try color(chip.minX - AskComposerMetrics.controlGap / 2))
        }
        func differ(_ a: NSColor, _ b: NSColor) -> Bool {
            abs(a.redComponent - b.redComponent) + abs(a.greenComponent - b.greenComponent)
                + abs(a.blueComponent - b.blueComponent) > 0.01
        }
        let everything = try fill("Everything")
        #expect(!differ(everything.chip, everything.card))
        let narrowed = try fill("Dictations")
        #expect(differ(narrowed.chip, narrowed.card))
    }

    /// Increase Contrast outlines each control, so the outlines stand 8 pt apart and 12 pt from the model's name; the
    /// row still fits the narrowest composer.
    @Test(arguments: [320, 360, 680] as [CGFloat])
    func increaseContrastGivesTheOutlinesRoom(width: CGFloat) throws {
        let plain = controlFrames(Host(state: Self.state(), width: width))
        let frames = controlFrames(
            Host(state: Self.state(appearance: AskAppearance(increaseContrast: true)), width: width))
        let row = frames.values.sorted { $0.minX < $1.minX }
        #expect(row.count == Self.controls.count)
        for (left, right) in zip(row, row.dropFirst()) { #expect(right.minX - left.maxX >= 7.5, "\(row)") }
        #expect(try #require(row.last).maxX <= width - AskComposerMetrics.inset + 0.5, "\(row)")
        #expect(try #require(frames["model"]).width - #require(plain["model"]).width == 16)
    }

    @Test func narrowWidthsKeepOneEightyPointRowWithNothingClipped() {
        for width: CGFloat in [360, 390, 420, 460] {
            let host = Host(state: Self.state(lookInLabel: "Dictations + Chats"), width: width)
            #expect(host.cardHeight == AskComposerMetrics.oneLineHeight, "height at \(width)")
            let frames = controlFrames(host)
            #expect(Set(frames.keys) == Set(Self.controls), "controls at \(width)")
            let row = frames.values
            // One row: every control sits on the same 32 pt line, inside the card, with no overlap.
            for frame in row {
                #expect(frame.height == AskComposerMetrics.control, "control height at \(width)")
                #expect(frame.minY == AskComposerMetrics.inset, "row line at \(width)")
                #expect(frame.minX >= AskComposerMetrics.inset - 0.5, "inside the card at \(width)")
                #expect(frame.maxX <= width - AskComposerMetrics.inset + 0.5, "inside the card at \(width)")
            }
            let sorted = row.sorted { $0.minX < $1.minX }
            for (left, right) in zip(sorted, sorted.dropFirst()) {
                #expect(left.maxX <= right.minX + 0.5, "overlap at \(width)")
            }
            #expect(frames["lookIn"]?.width == AskComposerMetrics.control)
            var quickState = Self.state(lookInLabel: "Dictations + Chats")
            quickState.host = .quickAsk
            let quickFrames = controlFrames(Host(state: quickState, width: width))
            #expect(frames["model"]?.width == quickFrames["model"]?.width)
        }
    }

    @Test func sizeClassesFollowTheComposerWidth() {
        #expect(AskComposerSizeClass(composerWidth: 360) == .narrow)
        #expect(AskComposerSizeClass(composerWidth: 439) == .narrow)
        #expect(AskComposerSizeClass(composerWidth: 440) == .compact)
        #expect(AskComposerSizeClass(composerWidth: 559) == .compact)
        #expect(AskComposerSizeClass(composerWidth: 560) == .regular)
        #expect(!AskComposerSizeClass.showsHistoryHint(composerWidth: 459))
        #expect(AskComposerSizeClass.showsHistoryHint(composerWidth: 460))
    }

    @Test func webAndLookInFitOnTheSameControlRow() {
        for width: CGFloat in [360, 390, 460, 680] {
            var state = Self.state(lookInLabel: "Dictations + Chats")
            state.host = .quickAsk
            state.showsOpenInHalo = true
            state.web = .init(
                enabled: true, expanded: false, review: nil, canReview: false, invalidQuery: false)
            let host = Host(state: state, width: width)
            let enabled = host.frames()
            #expect(Set(enabled.keys) == Set(Self.controls + ["web", "openInHalo"]))
            #expect(host.cardHeight == AskComposerMetrics.oneLineHeight)
            let sorted = enabled.values.sorted { $0.minX < $1.minX }
            #expect(sorted.first?.minX ?? 0 >= AskComposerMetrics.inset - 0.5)
            #expect(sorted.last?.maxX ?? width <= width - AskComposerMetrics.inset + 0.5)
            #expect(sorted.allSatisfy { $0.minY == AskComposerMetrics.inset })
            for (left, right) in zip(sorted, sorted.dropFirst()) { #expect(left.maxX <= right.minX + 0.5) }

            state.web = .init(
                enabled: false, expanded: false, review: nil, canReview: false, invalidQuery: false)
            host.set(state: state, width: width)
            #expect(host.frames() == enabled)
        }
    }

    @Test func theLiveCapsuleIsAPill() {
        for timer in [false, true] {
            let size = AskLiveCapsule.size(withTimer: timer)
            #expect(size.width >= 1.4 * size.height)
        }
        let padding = AskLiveCapsule.markPadding
        #expect(padding.horizontal >= padding.vertical + 4)

        let live = AskComposerState.Mic.live(
            FloatingBarModel(kind: .listening(labeled: false)), timer: nil, value: "Listening")
        let host = Host(state: Self.state(mic: live), width: 680)
        let mic = host.frames()["mic"]
        #expect(mic != nil)
        #expect(mic?.size == AskLiveCapsule.size(withTimer: false))
        // The capsule grows leftward into the gap: Send does not move.
        let idle = Host(state: Self.state(), width: 680)
        #expect(host.frames()["send"] == idle.frames()["send"])
        #expect(mic?.maxX == idle.frames()["mic"]?.maxX)
    }

    @Test func sendAndStopAreOneElement() {
        let send = Self.state(canSend: true)
        let stop = Self.state(sendSlot: .stop)
        #expect(send.sendLabel == "Send")
        #expect(stop.sendLabel == "Stop reply")
        #expect(Self.state(sendSlot: .sendAsNewVersion, canSend: true).sendLabel == "Send as a new version")
        #expect(stop.sendEnabled)
        #expect(!Self.state().sendEnabled)
        // One control reports one frame in both states, at the same place, so VoiceOver focus stays on it.
        let host = Host(state: send, text: "Hi", width: 680)
        let before = host.frames()["send"]
        host.set(state: stop, width: 680)
        #expect(before != nil)
        #expect(host.frames()["send"] == before)
        #expect(host.frames().keys.filter { $0 == "send" }.count == 1)
    }

    /// The window takes its minimum height from the composer's height at the narrowest proposal. The review of a long
    /// query must not grow that past the window, which would push the whole window's content out of view.
    @Test func reviewingALongWebQueryKeepsTheMinimumHeightSmall() {
        var state = Self.state()
        state.web = .init(
            enabled: true, expanded: true,
            review: .init(
                provider: "SearXNG", endpoint: URL(string: "https://search.example.org/search")!,
                query: String(repeating: "release checklist ", count: 28)),
            canReview: true, invalidQuery: false)
        let composer = AskComposerView(
            text: .constant(""), state: state, actions: AskComposerActions(), isLongPaste: { _ in false })
        let minimum = NSHostingController(rootView: composer).sizeThatFits(in: CGSize(width: 0, height: 0))
        #expect(minimum.height < 560, "minimum \(minimum)")
    }

    @Test func onlyIncreaseContrastDrawsTheComposerEdge() {
        let contrast = AskAppearance(increaseContrast: true)
        #expect(contrast.composerEdge(focused: false)?.token == AskAppearance.borderHC)
        #expect(contrast.composerEdge(focused: true)?.token == HaloTokens.Color.graphite)
        #expect(contrast.composerEdge(focused: true)?.width == 2)
        // No outline at rest or focused (CLEAN COMPOSER, D41).
        #expect(AskAppearance().composerEdge(focused: false) == nil)
        #expect(AskAppearance().composerEdge(focused: true) == nil)
    }
}
