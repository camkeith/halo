import AppKit
import SwiftUI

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
    /// Where the words wrap. SwiftUI's `Text` names no line break strategy and AppKit's own default is not the one it
    /// uses, so the rows name it here. A row that wrapped another way would move the words when the audio becomes
    /// ready, so `aRowMeasuresAsTheTextItReplaces` and `aRowBreaksItsLinesWhereTextDoes` measure both on the running
    /// macOS and name what each strategy does when they disagree.
    static var textStrategy: NSParagraphStyle.LineBreakStrategy { strategyOverride ?? systemStrategy }

    /// Tests only: wrap by another strategy, to measure which one `Text` uses on this macOS.
    static var strategyOverride: NSParagraphStyle.LineBreakStrategy?

    /// `.standard` is what `Text` wraps by on macOS 27. On macOS 26 it wraps Japanese and Chinese elsewhere than
    /// `Text` does, and keeps a short last word company as `Text` does, so there the rows name the two strategies
    /// AppKit spells out and leave out whatever else `.standard` holds.
    private static let systemStrategy: NSParagraphStyle.LineBreakStrategy = {
        if #available(macOS 27.0, *) { return .standard }
        return [.pushOut, .hangulWordPriority]
    }()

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
            view.textStorage?.setAttributedString(Self.attributed(row.text, color: color))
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
        guard let height = Self.height(of: view, width: width) else { return nil }
        context.coordinator.measured = (width, height)
        return CGSize(width: width, height: height)
    }

    /// The line's words as a row shows them. The tests pass another strategy to measure what each one wraps by.
    static func attributed(
        _ text: String, color: ColorToken, strategy: NSParagraphStyle.LineBreakStrategy? = textStrategy
    ) -> NSAttributedString {
        DictationDetailScrollView.reading(
            text, size: style.size, lineHeight: style.lineHeight - lineSpacing, lineSpacing: lineSpacing,
            paragraphGap: 0, color: color, breaksAsText: strategy)
    }

    /// A text view's whole text at a width, in whole lines. Nil when it has no layout manager. The tests measure the
    /// rows through this, so they measure what the page lays out.
    static func height(of view: ReadingTextView, width: CGFloat) -> CGFloat? {
        guard let manager = view.textLayoutManager, let container = view.textContainer else { return nil }
        container.size = CGSize(width: width, height: .greatestFiniteMagnitude)
        manager.ensureLayout(for: manager.documentRange)
        // Whole lines: the last one has its spacing too.
        let lines = max((manager.usageBoundsForTextContainer.height / style.lineHeight).rounded(.up), 1)
        return lines * style.lineHeight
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
