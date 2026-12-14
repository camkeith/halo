import AppKit
import PDFKit
import SwiftUI

/// An attachment in the Reading view. Every one is drawn by a view provider, never an
/// `NSTextAttachmentCell`, so the view stays on TextKit 2 (design D5, K3). The attachment owns
/// its one content view: TextKit 2 asks the attachment, not the provider, for its bounds.
final class ReadingTextAttachment: NSTextAttachment {
    let kind: ReadingAttachment.Kind
    weak var renderer: ReadingRenderer?
    /// The view the provider shows, made once on the main actor.
    nonisolated(unsafe) private var content: NSView?
    /// The provider showing the content, to lay it out again when its size changes.
    nonisolated(unsafe) weak var provider: ReadingAttachmentViewProvider?

    init(kind: ReadingAttachment.Kind, renderer: ReadingRenderer) {
        self.kind = kind
        self.renderer = renderer
        super.init(data: nil, ofType: nil)
        allowsTextAttachmentView = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Reading attachments are created in code") }

    /// Nothing is drawn under the view: without this TextKit draws a generic file icon.
    override func image(
        for bounds: CGRect, attributes: [NSAttributedString.Key: Any], location: any NSTextLocation,
        textContainer: NSTextContainer?
    ) -> NSImage? {
        NSImage(size: bounds.size)
    }

    @MainActor func contentView() -> NSView {
        if let content { return content }
        let view = renderer?.makeView(for: kind, attachment: self) ?? NSView()
        content = view
        return view
    }

    override func viewProvider(
        for parentView: NSView?, location: any NSTextLocation, textContainer: NSTextContainer?
    ) -> NSTextAttachmentViewProvider? {
        nonisolated(unsafe) let provider = ReadingAttachmentViewProvider(
            textAttachment: self, parentView: parentView, textLayoutManager: textContainer?.textLayoutManager,
            location: location)
        self.provider = provider
        // The provider, not the attachment's default icon size, decides the bounds.
        provider.tracksTextAttachmentViewBounds = true
        // TextKit 2 places the provider's view as it lays out; it does not load it on demand.
        nonisolated(unsafe) let attachment = self
        MainActor.assumeIsolated { provider.view = attachment.contentView() }
        return provider
    }
}

/// A view an attachment shows: it knows its size for a line width.
@MainActor protocol ReadingAttachmentContent: NSView {
    func fittingSize(width: CGFloat) -> NSSize
    /// How far below the baseline the view's bottom sits (negative is below).
    var baselineOffset: CGFloat { get }
}

final class ReadingAttachmentViewProvider: NSTextAttachmentViewProvider {
    override func loadView() {
        nonisolated(unsafe) let provider = self
        MainActor.assumeIsolated {
            provider.view = (provider.textAttachment as? ReadingTextAttachment)?.contentView() ?? NSView()
        }
    }

    override func attachmentBounds(
        for attributes: [NSAttributedString.Key: Any], location: any NSTextLocation, textContainer: NSTextContainer?,
        proposedLineFragment: CGRect, position: CGPoint
    ) -> CGRect {
        nonisolated(unsafe) let attachment = textAttachment as? ReadingTextAttachment
        let padding = (textContainer?.lineFragmentPadding ?? 0) * 2
        let width = max(1, proposedLineFragment.width - padding)
        return MainActor.assumeIsolated {
            guard let content = attachment?.contentView() as? any ReadingAttachmentContent else { return .zero }
            let size = content.fittingSize(width: width)
            return CGRect(x: 0, y: content.baselineOffset, width: size.width, height: size.height)
        }
    }

    /// Lays the attachment out again after its content changed size (a loaded image).
    @MainActor func invalidate() {
        guard let layoutManager = textLayoutManager,
            let end = layoutManager.location(location, offsetBy: 1),
            let range = NSTextRange(location: location, end: end)
        else { return }
        layoutManager.invalidateLayout(for: range)
        layoutManager.textViewportLayoutController.layoutViewport()
    }
}

// MARK: - Views

extension ReadingRenderer {
    func makeView(for kind: ReadingAttachment.Kind, attachment: ReadingTextAttachment) -> NSView {
        let scale = palette.scale
        switch kind {
        case .taskBox(let checked, let sourceOffset, let label):
            return TaskBoxView(checked: checked, label: label) { [weak self] in
                self?.actions.toggleTask(sourceOffset)
            }
        case .rule:
            return RuleView()
        case .calloutIcon(let type):
            return CalloutIconView(type: type, size: (15 * scale).rounded())
        case .table(let table):
            return HostedAttachmentView(
                ReadingTableView(
                    table: table,
                    header: table.header.map { attributedCell($0, header: true) },
                    rows: table.rows.map { $0.map { attributedCell($0, header: false) } },
                    scale: scale
                )
                .environment(
                    \.openURL,
                    OpenURLAction { [weak self] url in
                        self?.follow(url.absoluteString)
                        return .handled
                    }))
        case .image(let name):
            guard let data = plan?.files[name], let image = NSImage(data: data) else {
                return MissingFileView(name: name, font: palette.body)
            }
            return ImageEmbedView(image: image, name: name)
        case .pdf(let name):
            guard let data = plan?.files[name], let document = PDFDocument(data: data) else {
                return MissingFileView(name: name, font: palette.body)
            }
            let policy = policy
            return HostedAttachmentView(
                PDFCardView(name: name, document: document) { [weak attachment] in
                    guard let window = attachment?.provider?.view?.window else { return }
                    PDFSheet(document: document, name: name, policy: policy).present(on: window)
                })
        case .remoteImage(let index):
            guard let group = remoteImages else { return NSView() }
            let hosted = HostedAttachmentView(RemoteImageView(group: group, index: index))
            group.onSizeChange[index] = { [weak attachment, weak hosted] in
                hosted?.remeasure()
                attachment?.provider?.invalidate()
            }
            return hosted
        }
    }

    /// A table cell's text as SwiftUI shows it, links routed back through `follow(_:)`.
    func attributedCell(_ cell: ReadingTable.Cell, header: Bool) -> AttributedString {
        let text = NSMutableAttributedString(
            string: cell.text,
            attributes: [
                .font: header ? palette.font(palette.body, bold: true, italic: false) : palette.body,
                .foregroundColor: palette.ink,
            ])
        apply(cell.runs.sorted { $0.role.order < $1.role.order }[...], to: text)
        var result = AttributedString()
        text.enumerateAttributes(in: NSRange(location: 0, length: text.length)) { attributes, range, _ in
            var piece = AttributedString(text.attributedSubstring(from: range).string)
            if let font = attributes[.font] as? NSFont { piece.swiftUI.font = Font(font) }
            if let color = attributes[.foregroundColor] as? NSColor {
                piece.swiftUI.foregroundColor = Color(nsColor: color)
            }
            if let raw = attributes[.underlineStyle] as? Int, raw != 0 {
                let style = NSUnderlineStyle(rawValue: raw)
                piece.swiftUI.underlineStyle = Text.LineStyle(pattern: style.contains(.patternDot) ? .dot : .solid)
            }
            if let value = attributes[.link] as? String, let url = URL(string: value) { piece.link = url }
            if attributes[.haloInlineFill] != nil { piece.swiftUI.backgroundColor = HaloTokens.Color.sunken.color }
            result += piece
        }
        return result
    }
}

/// A hosted SwiftUI attachment whose height follows the line's width.
final class HostedAttachmentView: NSHostingView<AnyView>, ReadingAttachmentContent {
    private let measure: NSHostingController<AnyView>
    private var measured: (width: CGFloat, size: NSSize)?

    init<Content: View>(_ content: Content) {
        let root = AnyView(content)
        measure = NSHostingController(rootView: root)
        super.init(rootView: root)
        sizingOptions = []
    }

    @available(*, unavailable)
    required init(rootView: AnyView) { fatalError("init(rootView:) is not used") }

    required init?(coder: NSCoder) { nil }

    var baselineOffset: CGFloat { 0 }

    func fittingSize(width: CGFloat) -> NSSize {
        if let measured, measured.width == width { return measured.size }
        let fitted = measure.sizeThatFits(in: CGSize(width: width, height: 100_000))
        let size = NSSize(width: min(width, ceil(fitted.width)), height: ceil(fitted.height))
        measured = (width, size)
        return size
    }

    /// Forgets the measured size, after the content changed.
    func remeasure() { measured = nil }
}

/// A thematic break: a 1 pt `rule` line across the measure.
final class RuleView: NSView, ReadingAttachmentContent {
    override var isFlipped: Bool { true }
    var baselineOffset: CGFloat { 0 }

    func fittingSize(width: CGFloat) -> NSSize { NSSize(width: width, height: HaloTokens.Spacing.lg) }

    override func draw(_ dirtyRect: NSRect) {
        HaloTokens.Color.rule.nsColor.setFill()
        NSRect(x: 0, y: (bounds.height / 2).rounded(.down), width: bounds.width, height: 1).fill()
    }

    override func isAccessibilityElement() -> Bool { false }
}

/// A task list box (design D5): a checkbox that asks the App to toggle the `[ ]` in the note.
final class TaskBoxView: NSButton, ReadingAttachmentContent {
    private let onToggle: @MainActor () -> Void

    init(checked: Bool, label: String, onToggle: @escaping @MainActor () -> Void) {
        self.onToggle = onToggle
        super.init(frame: .zero)
        setButtonType(.switch)
        title = ""
        state = checked ? .on : .off
        target = self
        action = #selector(toggle(_:))
        setAccessibilityLabel(label.isEmpty ? "Task" : label)
    }

    required init?(coder: NSCoder) { nil }

    var baselineOffset: CGFloat { -3 }

    func fittingSize(width: CGFloat) -> NSSize { intrinsicContentSize }

    @objc private func toggle(_ sender: Any?) { onToggle() }

    // A checkbox with its checked state for VoiceOver, whatever the cell reports.
    override func accessibilityRole() -> NSAccessibility.Role? { .checkBox }
    override func accessibilityValue() -> Any? { NSNumber(value: state == .on ? 1 : 0) }
}

/// The SF Symbol of a callout type (design D5).
final class CalloutIconView: NSImageView, ReadingAttachmentContent {
    static func symbol(for type: String) -> String {
        switch type {
        case "tip": "lightbulb"
        case "warning": "exclamationmark.triangle"
        case "danger": "xmark.octagon"
        case "quote": "quote.opening"
        default: "info.circle"
        }
    }

    private let side: CGFloat

    init(type: String, size: CGFloat) {
        side = size
        super.init(frame: NSRect(x: 0, y: 0, width: size, height: size))
        image = NSImage(systemSymbolName: Self.symbol(for: type), accessibilityDescription: type.capitalized)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: size - 2, weight: .medium))
        contentTintColor = HaloTokens.Color.ink2.nsColor
        imageScaling = .scaleProportionallyDown
    }

    required init?(coder: NSCoder) { nil }

    var baselineOffset: CGFloat { -2 }

    func fittingSize(width: CGFloat) -> NSSize { NSSize(width: side, height: side) }
}

/// An image embed, decoded in memory and drawn at its natural width capped to the measure.
final class ImageEmbedView: NSImageView, ReadingAttachmentContent {
    init(image: NSImage, name: String) {
        super.init(frame: .zero)
        self.image = image
        imageScaling = .scaleProportionallyUpOrDown
        setAccessibilityLabel(name)
    }

    required init?(coder: NSCoder) { nil }

    var baselineOffset: CGFloat { 0 }

    func fittingSize(width: CGFloat) -> NSSize {
        guard let size = image?.size, size.width > 0, size.height > 0 else { return .zero }
        let shown = min(width, size.width)
        return NSSize(width: shown, height: (size.height * shown / size.width).rounded())
    }
}

/// An attachment Halo cannot show: its name with the dotted underline of an unresolved link.
final class MissingFileView: NSTextField, ReadingAttachmentContent {
    init(name: String, font: NSFont) {
        super.init(frame: .zero)
        attributedStringValue = NSAttributedString(
            string: name,
            attributes: [
                .font: font, .foregroundColor: HaloTokens.Color.ink.nsColor,
                .underlineStyle: NSUnderlineStyle([.single, .patternDot]).rawValue,
            ])
        isEditable = false
        isBordered = false
        drawsBackground = false
    }

    required init?(coder: NSCoder) { nil }

    var baselineOffset: CGFloat { -4 }

    func fittingSize(width: CGFloat) -> NSSize {
        let size = cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: width, height: 1000)) ?? .zero
        return NSSize(width: min(width, ceil(size.width)), height: ceil(size.height))
    }
}

// MARK: - Tables

/// A GFM table or the properties table, hosted in a view provider (TextKit 2 has no
/// `NSTextTable`, K3). Each cell is one accessibility element named by its headers.
struct ReadingTableView: View {
    let table: ReadingTable
    let header: [AttributedString]
    let rows: [[AttributedString]]
    let scale: CGFloat

    var body: some View {
        let columns = table.columnCount
        Grid(alignment: .leading, horizontalSpacing: HaloTokens.Spacing.lg, verticalSpacing: HaloTokens.Spacing.xs) {
            if !header.isEmpty {
                GridRow {
                    ForEach(0..<columns, id: \.self) { column in
                        cell(column < header.count ? header[column] : AttributedString(), column: column)
                            .accessibilityLabel(table.headerAccessibilityLabel(column: column))
                            .accessibilityAddTraits(.isHeader)
                    }
                }
                divider(columns)
            }
            ForEach(rows.indices, id: \.self) { row in
                GridRow {
                    ForEach(0..<columns, id: \.self) { column in
                        cell(column < rows[row].count ? rows[row][column] : AttributedString(), column: column)
                            .foregroundStyle(
                                table.isProperties && column == 0
                                    ? HaloTokens.Color.ink2.color : HaloTokens.Color.ink.color
                            )
                            .accessibilityLabel(table.accessibilityLabel(row: row, column: column))
                    }
                }
                if row < rows.count - 1, !table.isProperties { divider(columns) }
            }
        }
        .tint(HaloTokens.Color.ink.color)
        .padding(.vertical, HaloTokens.Spacing.xs)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(table.isProperties ? "Properties" : "Table")
    }

    private func cell(_ text: AttributedString, column: Int) -> some View {
        Text(text)
            .lineSpacing(2 * scale)
            .fixedSize(horizontal: false, vertical: true)
            .gridColumnAlignment(horizontal(column))
            .accessibilityElement(children: .combine)
    }

    private func divider(_ columns: Int) -> some View {
        GridRow {
            Rectangle()
                .fill(HaloTokens.Color.rule.color)
                .frame(height: 1)
                .gridCellColumns(columns)
                .accessibilityHidden(true)
        }
    }

    private func horizontal(_ column: Int) -> HorizontalAlignment {
        switch column < table.alignments.count ? table.alignments[column] : .leading {
        case .leading: .leading
        case .center: .center
        case .trailing: .trailing
        }
    }
}

extension ReadingTable {
    func headerAccessibilityLabel(column: Int) -> String {
        column < header.count ? header[column].text : ""
    }
}

// MARK: - PDF

/// A PDF embed: its first page, its page count and Open (design D12).
struct PDFCardView: View {
    let name: String
    let thumbnail: NSImage?
    let pageCount: Int
    let open: @MainActor () -> Void

    init(name: String, document: PDFDocument, open: @escaping @MainActor () -> Void) {
        self.name = name
        pageCount = document.pageCount
        thumbnail = document.page(at: 0)?.thumbnail(of: NSSize(width: 192, height: 256), for: .mediaBox)
        self.open = open
    }

    static func pages(_ count: Int) -> String { count == 1 ? "1 page" : "\(count) pages" }

    var body: some View {
        HStack(alignment: .top, spacing: HaloTokens.Spacing.md) {
            if let thumbnail {
                Image(nsImage: thumbnail)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 96)
                    .clipShape(RoundedRectangle(cornerRadius: HaloTokens.Radius.sm))
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: HaloTokens.Spacing.xs) {
                Text(name)
                    .haloTextStyle(HaloTokens.Typography.label)
                    .foregroundStyle(HaloTokens.Color.ink.color)
                Text(Self.pages(pageCount))
                    .haloTextStyle(HaloTokens.Typography.monoMeta)
                    .foregroundStyle(HaloTokens.Color.ink2.color)
                Button("Open", action: open)
                    .buttonStyle(HaloButtonStyle(.secondary, size: .small))
                    .padding(.top, HaloTokens.Spacing.xs)
            }
            Spacer(minLength: 0)
        }
        .padding(HaloTokens.Spacing.md)
        .frame(maxWidth: 420, alignment: .leading)
        .background(
            HaloTokens.Color.sunken.color, in: RoundedRectangle(cornerRadius: HaloTokens.Radius.lg)
        )
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(name), \(Self.pages(pageCount))")
    }
}

/// The PDF sheet: `PDFView` from memory. Its delegate sends every link through `LinkPolicy`,
/// so a link inside a PDF never reaches `NSWorkspace` directly (design D12).
@MainActor public final class PDFSheet: NSObject, PDFViewDelegate {
    public let panel: NSPanel
    let pdfView = PDFView()
    let policy: LinkPolicy
    private static var shown: [PDFSheet] = []

    public init(document: PDFDocument, name: String, policy: LinkPolicy) {
        self.policy = policy
        panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 720, height: 640), styleMask: [.titled, .resizable],
            backing: .buffered, defer: true)
        super.init()
        panel.isRestorable = false
        panel.title = name
        panel.isReleasedWhenClosed = false
        pdfView.document = document
        pdfView.autoScales = true
        pdfView.backgroundColor = HaloTokens.Color.ground.nsColor
        pdfView.delegate = self

        let done = NSButton(title: "Done", target: self, action: #selector(close(_:)))
        done.keyEquivalent = "\r"
        done.bezelStyle = .push
        let bar = NSStackView(views: [NSView(), done])
        bar.edgeInsets = NSEdgeInsets(
            top: HaloTokens.Spacing.sm, left: HaloTokens.Spacing.lg, bottom: HaloTokens.Spacing.lg,
            right: HaloTokens.Spacing.lg)
        let stack = NSStackView(views: [pdfView, bar])
        stack.orientation = .vertical
        stack.spacing = 0
        stack.setHuggingPriority(.defaultLow, for: .vertical)
        pdfView.setContentHuggingPriority(.defaultLow, for: .vertical)
        panel.contentView = stack
    }

    public func present(on window: NSWindow) {
        // Never larger than the window it hangs from, so Done stays inside it.
        let room = window.contentLayoutRect.size
        panel.setContentSize(
            NSSize(
                width: min(720, room.width - 2 * HaloTokens.Spacing.xl),
                height: min(640, room.height - HaloTokens.Spacing.xl)))
        Self.shown.append(self)
        window.beginSheet(panel) { [weak self] _ in
            MainActor.assumeIsolated { Self.shown.removeAll { $0 === self } }
        }
    }

    @objc private func close(_ sender: Any?) {
        panel.sheetParent?.endSheet(panel)
    }

    public nonisolated func pdfViewWillClick(onLink sender: PDFView, with url: URL) {
        MainActor.assumeIsolated { _ = policy.open(url) }
    }
}

// MARK: - Remote images

/// The remote images of one rendered note (design D12). Nothing loads until the owner presses
/// Load or Load All; `LinkPolicy` asks first when the image is in text from outside Halo.
@MainActor @Observable public final class RemoteImageGroup {
    public enum State: Equatable, Sendable {
        case idle, loading, loaded, failed, offline
    }

    public let images: [RemoteImage]
    public private(set) var states: [State]
    private(set) var loaded: [Int: NSImage] = [:]
    @ObservationIgnored let policy: LinkPolicy
    @ObservationIgnored var onSizeChange: [Int: @MainActor () -> Void] = [:]

    init(images: [RemoteImage], policy: LinkPolicy) {
        self.images = images
        states = Array(repeating: .idle, count: images.count)
        self.policy = policy
    }

    /// Load All shows on the first placeholder when a note has two or more.
    func offersLoadAll(at index: Int) -> Bool { index == 0 && images.count >= 2 }

    public func load(_ index: Int) async {
        guard images.indices.contains(index), states[index] != .loading, states[index] != .loaded else { return }
        states[index] = .loading
        finish(index, await policy.load(images[index]))
    }

    public func loadAll() async {
        let pending = images.indices.filter { [.idle, .failed, .offline].contains(states[$0]) }
        guard !pending.isEmpty else { return }
        for index in pending { states[index] = .loading }
        let results = await policy.loadAll(pending.map { images[$0] })
        for index in pending { finish(index, results[images[index].url] ?? .declined) }
    }

    private func finish(_ index: Int, _ result: LinkPolicy.ImageLoad) {
        switch result {
        case .loaded(let data):
            guard let image = NSImage(data: data) else {
                states[index] = .failed
                return
            }
            loaded[index] = image
            states[index] = .loaded
            onSizeChange[index]?()
        case .failed:
            states[index] = .failed
        case .offline:
            states[index] = .offline
        case .declined:
            states[index] = .idle
        }
    }
}

/// A remote image: a 64 pt `sunken` placeholder that names the host it would leave the Mac
/// for, until the owner loads it.
struct RemoteImageView: View {
    let group: RemoteImageGroup
    let index: Int

    var body: some View {
        let image = group.images[index]
        if let loaded = group.loaded[index] {
            Image(nsImage: loaded)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(maxWidth: loaded.size.width, alignment: .leading)
                .accessibilityLabel("Image from \(image.host)")
        } else {
            HStack(spacing: HaloTokens.Spacing.md) {
                Text(Self.line(group.states[index], host: image.host))
                    .haloTextStyle(HaloTokens.Typography.callout)
                    .foregroundStyle(HaloTokens.Color.ink2.color)
                Spacer(minLength: HaloTokens.Spacing.sm)
                if group.states[index] == .loading {
                    ProgressView().controlSize(.small)
                } else {
                    if group.offersLoadAll(at: index) {
                        Button("Load All (\(group.images.count))") { Task { await group.loadAll() } }
                            .buttonStyle(HaloButtonStyle(.plain, size: .small))
                    }
                    Button(Self.loadTitle) { Task { await group.load(index) } }
                        .buttonStyle(HaloButtonStyle(.secondary, size: .small))
                        .accessibilityHint("Leaves this Mac: \(image.host)")
                }
            }
            .padding(.horizontal, HaloTokens.Spacing.md)
            .frame(height: 64)
            .frame(maxWidth: .infinity)
            .background(HaloTokens.Color.sunken.color, in: RoundedRectangle(cornerRadius: HaloTokens.Radius.lg))
            .accessibilityElement(children: .contain)
            .accessibilityLabel(Self.placeholderLabel(host: image.host))
        }
    }

    /// The placeholder's line: where the image would come from, or why it did not load.
    static func line(_ state: RemoteImageGroup.State, host: String) -> String {
        switch state {
        case .failed: "Couldn't load the image from \(host)."
        case .offline: offlineLine
        default: "Leaves this Mac: \(host)"
        }
    }

    /// Offline in Settings › Privacy stops remote images too, so a click says why nothing loaded.
    static let offlineLine = "Halo is Offline. Turn off Offline in Settings > Privacy to load it."

    /// What VoiceOver reads for a placeholder, before its Load image button (task 11.5).
    static let loadTitle = "Load image"

    static func placeholderLabel(host: String) -> String { "Remote image from \(host), not loaded" }
}
