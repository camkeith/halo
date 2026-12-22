import AppKit
import SwiftUI

/// One transcript line's words until the meeting's audio is ready, or when it has none.
struct MeetingRowPlainText: View {
    let row: MeetingRow
    let cited: Bool

    var body: some View {
        Text(row.text)
            .haloTextStyle(HaloTokens.Typography.readingHuman)
            .foregroundStyle(cited ? HaloTokens.Color.ink.color : row.textToken.color)
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
            .modifier(WrapsAsTextKit())
    }
}

/// Keeps a `Text` wrapping where `MeetingRowText` does, so no word moves when the text view takes over. On macOS 26 a
/// `Text` takes more Japanese and Chinese characters down to a short last line than TextKit does, and past 10,240
/// UTF-16 units it measures without kerning, except while something reads its layout. On macOS 27 both wrap alike.
private struct WrapsAsTextKit: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 27.0, *) {
            content
        } else {
            content.onPreferenceChange(Text.LayoutKey.self) { _ in }
        }
    }
}

/// One transcript line's words in the text view Dictations reads with (add-meeting-replay D1), so playback can darken
/// them. It looks and measures as the SwiftUI `Text` it replaces once the meeting's audio is ready.
struct MeetingRowText: NSViewRepresentable {
    let row: MeetingRow
    let cited: Bool
    let reader: MeetingReplayReader
    /// The line's own actions, under the text's menu.
    let menuItems: @MainActor () -> [NSMenuItem]

    @MainActor final class Coordinator {
        fileprivate weak var reader: MeetingReplayReader?
        fileprivate var text: String?
        fileprivate var color: ColorToken?
        /// The last width measured and its height.
        fileprivate var measured: (width: CGFloat, height: CGFloat)?
    }

    private static let style = HaloTokens.Typography.readingHuman
    /// AppKit puts a fixed line height's extra space above the letters and SwiftUI puts it below, so here it is space
    /// between lines: the letters must not move when the audio becomes ready (`MeetingReplayReaderTests` compares).
    private static let lineSpacing: CGFloat = 3
    nonisolated static let firstBaseline: CGFloat = 14

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> ReadingTextView {
        let view = ReadingTextView(usingTextLayoutManager: true)
        view.isEditable = false
        view.isSelectable = true
        view.isRichText = false
        view.drawsBackground = false
        // From the start, as in Dictations: the current word's fill needs the layer before the first draw.
        view.wantsLayer = true
        view.textContainerInset = .zero
        view.textContainer?.lineFragmentPadding = 0
        view.textContainer?.widthTracksTextView = true
        // SwiftUI sets the frame from `sizeThatFits`.
        view.isVerticallyResizable = false
        view.isHorizontallyResizable = false
        view.isLine = true
        view.playedColor = HaloTokens.Color.ink.nsColor
        return view
    }

    func updateNSView(_ view: ReadingTextView, context: Context) {
        let coordinator = context.coordinator
        let color = cited ? HaloTokens.Color.ink : row.textToken
        if coordinator.text != row.text || coordinator.color != color {
            if coordinator.text != row.text { coordinator.measured = nil }
            coordinator.text = row.text
            coordinator.color = color
            view.textStorage?.setAttributedString(
                DictationDetailScrollView.reading(
                    row.text, size: Self.style.size, lineHeight: Self.style.lineHeight - Self.lineSpacing,
                    lineSpacing: Self.lineSpacing, paragraphGap: 0, color: color, breaksAsText: true))
            view.resetHighlight()
        }
        view.extraItems = menuItems
        view.togglePlay = { [weak reader] in reader?.toggle() }
        view.scrolledByKey = { [weak reader] in reader?.keyScrolls() }
        coordinator.reader = reader
        reader.register(view, lineID: row.id)
    }

    static func dismantleNSView(_ view: ReadingTextView, coordinator: Coordinator) {
        coordinator.reader?.unregister(view)
    }

    /// The whole text's height at the width offered: TextKit 2 only estimates text it has not laid out.
    func sizeThatFits(_ proposal: ProposedViewSize, nsView view: ReadingTextView, context: Context) -> CGSize? {
        let width = proposal.width ?? 0
        // A stack also asks for the least and the most this can take. It fills what it is given.
        guard width > 0, width < 10_000 else { return CGSize(width: width, height: Self.style.lineHeight) }
        if let measured = context.coordinator.measured, measured.width == width {
            return CGSize(width: width, height: measured.height)
        }
        guard let manager = view.textLayoutManager, let container = view.textContainer else { return nil }
        container.size = CGSize(width: width, height: .greatestFiniteMagnitude)
        manager.ensureLayout(for: manager.documentRange)
        // Whole lines: the last one has its spacing too.
        let lines = max((manager.usageBoundsForTextContainer.height / Self.style.lineHeight).rounded(.up), 1)
        let height = lines * Self.style.lineHeight
        context.coordinator.measured = (width, height)
        return CGSize(width: width, height: height)
    }
}

/// A menu item that runs a closure. A menu item does not keep its target, so it carries it.
@MainActor final class MenuAction: NSObject, NSMenuItemValidation {
    private let isEnabled: Bool
    private let run: @MainActor () -> Void

    private init(isEnabled: Bool, run: @escaping @MainActor () -> Void) {
        self.isEnabled = isEnabled
        self.run = run
    }

    static func item(_ title: String, isEnabled: Bool = true, run: @escaping @MainActor () -> Void) -> NSMenuItem {
        let action = MenuAction(isEnabled: isEnabled, run: run)
        let item = NSMenuItem(title: title, action: #selector(choose(_:)), keyEquivalent: "")
        item.target = action
        item.representedObject = action
        return item
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool { isEnabled }

    @objc private func choose(_ sender: Any?) { run() }
}
