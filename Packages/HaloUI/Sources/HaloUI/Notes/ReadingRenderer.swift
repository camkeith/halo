import AppKit
import HaloNotes

/// What the Reading view does when the owner clicks (design D5, D12): note links and task
/// boxes go to the App; links that leave Halo and remote images go through `LinkPolicy`.
public struct ReadingActions {
    /// Follows a note link (an unresolved one creates the note, design D9).
    public var openNote: @MainActor (Link) -> Void
    /// Toggles the task box whose `[` is at this source offset.
    public var toggleTask: @MainActor (Int) -> Void
    public var links: LinkOpener
    /// Whether a note link's note and anchor exist; an unresolved one gets a dotted underline.
    public var resolver: SourceLinkResolver?

    public init(
        openNote: @escaping @MainActor (Link) -> Void, toggleTask: @escaping @MainActor (Int) -> Void,
        links: LinkOpener, resolver: SourceLinkResolver? = nil
    ) {
        self.openNote = openNote
        self.toggleTask = toggleTask
        self.links = links
        self.resolver = resolver
    }

    public static var inert: ReadingActions {
        ReadingActions(openNote: { _ in }, toggleTask: { _ in }, links: .inert)
    }
}

/// The Reading view's main-actor half (design D5): materializes a `ReadingPlan` into a
/// read-only `HaloTextView` with fonts, attributes and view-provider attachments. Paragraph
/// styles and attachments land at once; inline styles land viewport first, in chunks, and a
/// newer render drops a stale pass. The note's text is never touched.
@MainActor public final class ReadingRenderer {
    /// Plans up to this many UTF-16 units are styled in one main-actor turn.
    static let synchronousLimit = 64_000
    /// Inline runs applied per main-actor turn after the first screen.
    static let chunkSize = 400
    /// Display units around the anchor styled before the first screen is shown.
    static let viewportWindow = 24_000
    static let linkPrefix = "halo-reading-link:"

    public let readingStyle: ReadingStyle
    public var actions: ReadingActions {
        didSet { policy = LinkPolicy(opener: actions.links) }
    }
    public private(set) var plan: ReadingPlan?
    /// The remote images of the shown plan, loaded only when the owner asks.
    public private(set) var remoteImages: RemoteImageGroup?

    weak var textView: HaloTextView?
    private(set) var policy: LinkPolicy
    private(set) var palette: SourceStylePalette
    private var links: [ReadingLink] = []
    private var generation = 0
    private var pass: Task<Void, Never>?

    public init(readingStyle: ReadingStyle, actions: ReadingActions) {
        self.readingStyle = readingStyle
        self.actions = actions
        policy = LinkPolicy(opener: actions.links)
        palette = SourceStylePalette(style: readingStyle)
    }

    /// Shows `plan` in `view`, styling the text around `anchor` (a display offset) first.
    public func render(_ plan: ReadingPlan, into view: HaloTextView, anchor: Int = 0) {
        generation += 1
        pass?.cancel()
        pass = nil
        self.plan = plan
        textView = view
        configure(view)
        palette = SourceStylePalette(style: readingStyle)
        links = []
        remoteImages = plan.remoteImages.isEmpty ? nil : RemoteImageGroup(images: plan.remoteImages, policy: policy)

        let text = NSMutableAttributedString(string: plan.text, attributes: baseAttributes)
        for attachment in plan.attachments where attachment.location < text.length {
            text.addAttribute(
                .attachment, value: ReadingTextAttachment(kind: attachment.kind, renderer: self),
                range: NSRange(location: attachment.location, length: 1))
        }
        let blockRuns = plan.runs.filter(\.role.isBlock)
        let inlineRuns = plan.runs.filter { !$0.role.isBlock }.sorted { $0.role.order < $1.role.order }
        applyBlocks(blockRuns, to: text)

        guard text.length > Self.synchronousLimit else {
            apply(inlineRuns[...], to: text)
            view.textStorage?.setAttributedString(text)
            return
        }
        let window = NSRange(
            location: max(0, anchor - Self.viewportWindow / 4), length: Self.viewportWindow)
        let near = inlineRuns.filter { NSIntersectionRange($0.range, window).length > 0 }
        let far = inlineRuns.filter { NSIntersectionRange($0.range, window).length == 0 }
        apply(near[...], to: text)
        view.textStorage?.setAttributedString(text)
        let current = generation
        pass = Task { @MainActor [weak self, weak view] in
            var index = 0
            while index < far.count {
                await Task.yield()
                guard let self, self.generation == current, let storage = view?.textStorage else { return }
                let chunk = far[index..<min(index + Self.chunkSize, far.count)]
                storage.beginEditing()
                self.apply(chunk, to: storage)
                storage.endEditing()
                index += Self.chunkSize
            }
        }
    }

    /// Renders the shown plan again, after a text size change.
    func restyle() {
        guard let plan, let textView else { return }
        render(plan, into: textView, anchor: textView.visibleCharacterRange?.location ?? 0)
    }

    /// Waits until the chunked pass finished (tests and snapshots).
    public func waitUntilIdle() async {
        await pass?.value
    }

    private func configure(_ view: HaloTextView) {
        view.sourceStyler = nil
        view.isEditable = false
        view.isSelectable = true
        view.readingStyle = readingStyle
        view.readingRenderer = self
        view.linkTextAttributes = [.cursor: NSCursor.pointingHand]
        view.linkHandler = { [weak self] value in self?.follow(value) }
    }

    // MARK: Links

    /// The `.link` value of a link: an index into this render's links.
    func linkValue(_ link: ReadingLink) -> String {
        links.append(link)
        return "\(Self.linkPrefix)\(links.count - 1)"
    }

    func link(for value: Any) -> ReadingLink? {
        let string = (value as? String) ?? (value as? URL)?.absoluteString ?? ""
        guard string.hasPrefix(Self.linkPrefix), let index = Int(string.dropFirst(Self.linkPrefix.count)),
            links.indices.contains(index)
        else { return nil }
        return links[index]
    }

    /// A click on a link in the Reading view (one click follows it, design D5).
    func follow(_ value: Any) {
        switch link(for: value) {
        case .note(let link): actions.openNote(link)
        case .url(let url): policy.open(url)
        case nil: break
        }
    }

    // MARK: Attributes

    private var baseAttributes: [NSAttributedString.Key: Any] {
        [.font: palette.body, .foregroundColor: palette.ink, .paragraphStyle: paragraph()]
    }

    private var gap: CGFloat { (HaloTokens.Layout.paragraphGap * palette.scale).rounded() }
    private var padding: CGFloat { HaloTokens.Spacing.sm }

    private func paragraph(
        lineHeight: CGFloat? = nil, before: CGFloat = 0, after: CGFloat? = nil, indent: CGFloat = 0,
        hanging: CGFloat = 0, inset: CGFloat = 0
    ) -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        let height = lineHeight ?? (20 * palette.scale).rounded()
        style.minimumLineHeight = height
        style.maximumLineHeight = height
        style.paragraphSpacingBefore = before
        style.paragraphSpacing = after ?? gap
        style.firstLineHeadIndent = indent + inset
        style.headIndent = indent + hanging + inset
        style.tailIndent = inset > 0 ? -inset : 0
        if hanging > 0 { style.tabStops = [NSTextTab(textAlignment: .left, location: indent + hanging + inset)] }
        style.defaultTabInterval = hanging > 0 ? hanging : 28
        return style
    }

    private func applyBlocks(_ runs: [ReadingRun], to text: NSMutableAttributedString) {
        let filled = paragraph(before: padding, after: gap + padding, inset: HaloTokens.Spacing.md)
        var embeds: [NSRange] = []
        for run in runs {
            let range = run.range
            switch run.role {
            case .heading(let level):
                let style = palette.headingParagraph(level: level).mutableCopy() as! NSMutableParagraphStyle
                style.paragraphSpacing = gap
                text.addAttributes([.font: palette.headingFont(level: level), .paragraphStyle: style], range: range)
            case .codeBlock:
                text.addAttributes([.font: palette.mono, .paragraphStyle: filled], range: range)
                fill(range, in: text, place: .single)
            case .quote, .callout:
                text.addAttribute(.paragraphStyle, value: filled, range: range)
                fill(range, in: text, place: .single)
            case .listItem(let depth):
                let indent = CGFloat(depth - 1) * (24 * palette.scale).rounded()
                text.addAttribute(
                    .paragraphStyle,
                    value: paragraph(
                        after: (4 * palette.scale).rounded(), indent: indent, hanging: (24 * palette.scale).rounded()),
                    range: range)
            case .footnoteDefinition:
                text.addAttributes(
                    [
                        .font: NSFont.systemFont(ofSize: (13 * palette.scale).rounded()),
                        .foregroundColor: palette.ink2,
                        .paragraphStyle: paragraph(
                            lineHeight: (18 * palette.scale).rounded(), after: (4 * palette.scale).rounded(),
                            hanging: (24 * palette.scale).rounded()),
                    ], range: range)
            case .html:
                text.addAttributes([.font: palette.mono, .foregroundColor: palette.ink2], range: range)
            case .message:
                text.addAttribute(.foregroundColor, value: palette.ink2, range: range)
            case .embed:
                embeds.append(range)
            default:
                break
            }
        }
        // An embed is one lg 8 block over all its paragraphs, inset like a quote.
        for range in embeds {
            let paragraphs = Self.paragraphs(in: range, of: text.string as NSString)
            for (index, paragraphRange) in paragraphs.enumerated() {
                let place = NoteBlockDecoration.at(line: index, of: paragraphs.count)
                let current =
                    (text.attribute(.paragraphStyle, at: paragraphRange.location, effectiveRange: nil)
                        as? NSParagraphStyle)
                    ?? paragraph()
                let style = current.mutableCopy() as! NSMutableParagraphStyle
                let inset = HaloTokens.Spacing.md
                style.firstLineHeadIndent += inset
                style.headIndent += inset
                style.tailIndent = -inset
                style.paragraphSpacingBefore = place.roundsTop ? padding : 0
                style.paragraphSpacing = place.roundsBottom ? gap + padding : (4 * palette.scale).rounded()
                text.addAttributes(
                    [.paragraphStyle: style, .haloBlockDecoration: place.rawValue, .haloBlockPadding: padding],
                    range: paragraphRange)
            }
        }
    }

    private func fill(_ range: NSRange, in text: NSMutableAttributedString, place: NoteBlockDecoration) {
        text.addAttributes([.haloBlockDecoration: place.rawValue, .haloBlockPadding: padding], range: range)
    }

    static func paragraphs(in range: NSRange, of text: NSString) -> [NSRange] {
        var paragraphs: [NSRange] = []
        var position = range.location
        while position < range.location + range.length {
            let paragraph = text.paragraphRange(for: NSRange(location: position, length: 0))
            paragraphs.append(paragraph)
            position = paragraph.location + paragraph.length
        }
        return paragraphs
    }

    func apply(_ runs: ArraySlice<ReadingRun>, to text: NSMutableAttributedString) {
        for run in runs {
            let range = NSIntersectionRange(run.range, NSRange(location: 0, length: text.length))
            guard range.length > 0 else { continue }
            switch run.role {
            case .strong, .calloutTitle, .embedTitle:
                traits(range, in: text, bold: true, italic: false)
            case .emphasis:
                traits(range, in: text, bold: false, italic: true)
            case .strikethrough:
                text.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: range)
            case .code:
                text.addAttributes([.font: palette.mono, .haloInlineFill: NoteInlineFill.token.rawValue], range: range)
            case .highlight:
                text.addAttribute(.haloInlineFill, value: NoteInlineFill.highlight.rawValue, range: range)
            case .link(let link):
                var attributes: [NSAttributedString.Key: Any] = [
                    .link: linkValue(link), .foregroundColor: palette.ink,
                    .underlineStyle: NSUnderlineStyle.single.rawValue,
                ]
                switch link {
                case .url(let url):
                    attributes[.toolTip] = LinkPolicy.hint(for: url)
                case .note(let note):
                    if actions.resolver?(note) == false {
                        attributes[.underlineStyle] = NSUnderlineStyle([.single, .patternDot]).rawValue
                    }
                }
                text.addAttributes(attributes, range: range)
            case .unresolved:
                text.addAttributes(
                    [
                        .foregroundColor: palette.ink,
                        .underlineStyle: NSUnderlineStyle([.single, .patternDot]).rawValue,
                    ], range: range)
            case .arrow:
                text.removeAttribute(.underlineStyle, range: range)
                text.addAttribute(.foregroundColor, value: palette.ink2, range: range)
            case .tag:
                text.addAttributes(
                    [.foregroundColor: palette.ink2, .haloInlineFill: NoteInlineFill.token.rawValue], range: range)
            case .footnoteReference:
                text.addAttributes(
                    [
                        .font: NSFont.systemFont(ofSize: max(11, (11 * palette.scale).rounded())),
                        .baselineOffset: (6 * palette.scale).rounded(), .foregroundColor: palette.ink2,
                    ], range: range)
            case .taint(let label):
                text.addAttribute(.haloTaint, value: label.rawValue, range: range)
            default:
                break
            }
        }
    }

    private func traits(_ range: NSRange, in text: NSMutableAttributedString, bold: Bool, italic: Bool) {
        text.enumerateAttribute(.font, in: range) { value, subrange, _ in
            let font = (value as? NSFont) ?? palette.body
            text.addAttribute(.font, value: palette.font(font, bold: bold, italic: italic), range: subrange)
        }
    }
}

extension NSAttributedString.Key {
    /// Vertical room around a Reading view block fill, as a `CGFloat`.
    static let haloBlockPadding = NSAttributedString.Key("io.github.camkeith.halo.blockPadding")
}

extension ReadingRole {
    /// Roles that set paragraph styles and fonts for whole blocks; they land first.
    var isBlock: Bool {
        switch self {
        case .heading, .codeBlock, .quote, .callout, .listItem, .footnoteDefinition, .html, .message, .embed: true
        default: false
        }
    }

    /// Inline roles land in this order, so a link's arrow drops the link's underline and
    /// traits apply to the font a code span set.
    var order: Int {
        switch self {
        case .code: 0
        case .strong, .emphasis, .calloutTitle, .embedTitle: 1
        case .link: 2
        case .unresolved: 3
        case .arrow: 4
        default: 5
        }
    }
}
