import AppKit
import HaloData
import PDFKit

/// Previews a message's attachments in a child panel of the host window (D10). Bytes come from memory: a draft's
/// own bytes (or the owner's file read when shown, never copied) or a sent version's decrypted blob. Nothing is
/// written to a temporary or library file; PDFKit, the image view and the text view all draw from `Data`.
final class AttachmentPreviewController: NSObject, NSWindowDelegate {
    struct Item {
        enum Source {
            /// A sent attachment, decrypted from the library on demand.
            case stored(hash: String)
            /// A draft's bytes, still only in memory.
            case memory(Data)
            /// A large draft read from the owner's own file when shown.
            case file(URL)
        }

        let source: Source
        let name: String
        /// The reader's kind code (`pdf`, `image`, `text`, `markdown`, `rtf`, `pasted`, other).
        let kind: String
        /// The card's thumbnail, drawn large for kinds Halo can't render.
        let thumbnail: Data?
        /// Pasted text offers Edit, which opens its editor.
        let edit: (@MainActor () -> Void)?

        init(
            source: Source, name: String, kind: String = "pdf", thumbnail: Data? = nil,
            edit: (@MainActor () -> Void)? = nil
        ) {
            self.source = source
            self.name = name
            self.kind = kind
            self.thumbnail = thumbnail
            self.edit = edit
        }

        init(hash: String, name: String) { self.init(source: .stored(hash: hash), name: name) }
    }

    private let store: LocalStore
    private var panel: PreviewPanel?
    private weak var anchor: NSView?
    private var items: [Item] = []
    private var index = 0
    private var load: Task<Void, Never>?
    private let pdf = PDFView()
    private let image = NSImageView()
    private let text = NSTextView()
    private lazy var textScroll: NSScrollView = {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.documentView = text
        text.isEditable = false
        text.isSelectable = true
        text.isRichText = true
        text.drawsBackground = false
        text.textContainerInset = NSSize(width: 16, height: 16)
        text.autoresizingMask = [.width]
        text.isVerticallyResizable = true
        text.textContainer?.widthTracksTextView = true
        return scroll
    }()
    private let status = NSTextField(wrappingLabelWithString: "")
    private let position = NSTextField(labelWithString: "")
    private lazy var previous = NSButton(title: "Previous", target: self, action: #selector(goBack))
    private lazy var next = NSButton(title: "Next", target: self, action: #selector(goForward))
    private lazy var editButton = NSButton(title: "Edit", target: self, action: #selector(editCurrent))

    init(store: LocalStore) { self.store = store }

    /// The kind shown for the current item, for tests and VoiceOver.
    private(set) var showing: Showing = .none
    enum Showing: Equatable { case none, pdf, image, text, thumbnail, failed }

    func show(_ items: [Item], at index: Int, from anchor: NSView) {
        guard items.indices.contains(index), let parent = anchor.window else { return }
        close()
        self.items = items
        self.index = index
        self.anchor = anchor

        let panel = PreviewPanel(
            contentRect: NSRect(x: 0, y: 0, width: 520, height: 560),
            styleMask: [.nonactivatingPanel, .titled, .closable, .resizable, .utilityWindow],
            backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.delegate = self
        panel.onClose = { [weak self] in self?.close() }
        panel.onStep = { [weak self] in self?.step($0) }
        self.panel = panel
        installContent(in: panel)
        panel.setFrameOrigin(
            NSPoint(x: parent.frame.midX - panel.frame.width / 2, y: parent.frame.midY - panel.frame.height / 2))
        parent.addChildWindow(panel, ordered: .above)
        render()
        panel.makeKeyAndOrderFront(nil)
    }

    func close() { panel?.close() }

    func windowWillClose(_ notification: Notification) {
        guard let panel, notification.object as? NSWindow === panel else { return }
        load?.cancel()
        load = nil
        clear()
        showing = .none
        items = []
        let parent = panel.parent
        parent?.removeChildWindow(panel)
        self.panel = nil
        if let anchor, let parent, anchor.window === parent {
            parent.makeFirstResponder(anchor)
        }
        anchor = nil
    }

    @objc private func goBack() { step(-1) }
    @objc private func goForward() { step(1) }

    @objc private func editCurrent() {
        guard items.indices.contains(index), let edit = items[index].edit else { return }
        close()
        edit()
    }

    private func step(_ delta: Int) {
        guard items.indices.contains(index + delta) else { return }
        index += delta
        render()
    }

    private func clear() {
        pdf.document = nil
        image.image = nil
        text.string = ""
        for view in [pdf, image, textScroll] { view.isHidden = true }
    }

    private func render() {
        load?.cancel()
        let item = items[index]
        panel?.title = item.name
        position.stringValue = "\(index + 1) of \(items.count)"
        position.isHidden = items.count < 2
        previous.isHidden = items.count < 2
        next.isHidden = items.count < 2
        previous.isEnabled = index > 0
        next.isEnabled = index + 1 < items.count
        editButton.isHidden = item.edit == nil
        clear()
        showing = .none
        status.stringValue = "Opening \(item.name)…"
        status.isHidden = false
        load = Task { [weak self, store] in
            let data: Data?
            switch item.source {
            case .stored(let hash): data = try? await store.blobData(hash: hash)
            case .memory(let bytes): data = bytes
            case .file(let url): data = try? Data(contentsOf: url, options: .mappedIfSafe)
            }
            guard !Task.isCancelled, let self else { return }
            self.present(data, for: item)
        }
    }

    private func present(_ data: Data?, for item: Item) {
        switch item.kind {
        case "pdf":
            if let document = data.flatMap(PDFDocument.init(data:)), document.pageCount > 0 {
                pdf.document = document
                pdf.isHidden = false
                showing = .pdf
            }
        case "image":
            if let picture = data.flatMap(NSImage.init(data:)) {
                image.image = picture
                image.isHidden = false
                showing = .image
            }
        case "text", "markdown", "pasted":
            if let data {
                text.string = String(decoding: data, as: UTF8.self)
                text.textColor = .labelColor
                text.font = .systemFont(ofSize: NSFont.systemFontSize)
                textScroll.isHidden = false
                showing = .text
            }
        case "rtf":
            if let data, let rich = NSAttributedString(rtf: data, documentAttributes: nil) {
                text.textStorage?.setAttributedString(rich)
                textScroll.isHidden = false
                showing = .text
            }
        default:
            image.image =
                item.thumbnail.flatMap(NSImage.init(data:))
                ?? NSImage(
                    systemSymbolName: "doc", accessibilityDescription: nil)
            image.isHidden = false
            showing = .thumbnail
            status.stringValue = "Halo can’t show this kind of file. Ask can still read its name."
            status.isHidden = false
            return
        }
        if showing == .none {
            showing = .failed
            status.stringValue = "Couldn’t open \(item.name)."
        } else {
            status.isHidden = true
        }
    }

    private func installContent(in panel: NSPanel) {
        let content = NSView()
        let controls = NSStackView(views: [previous, position, next, editButton])
        controls.spacing = 12
        // Else the row of buttons takes the window's height and the file none, and a picture gives the window its own
        // size in points.
        controls.setHuggingPriority(.required, for: .vertical)
        for axis in [NSLayoutConstraint.Orientation.horizontal, .vertical] {
            image.setContentCompressionResistancePriority(.fittingSizeCompression, for: axis)
            image.setContentHuggingPriority(.fittingSizeCompression, for: axis)
        }
        pdf.autoScales = true
        image.imageScaling = .scaleProportionallyUpOrDown
        status.alignment = .center
        status.textColor = .secondaryLabelColor
        for view in [pdf, image, textScroll, status, controls] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }
        var constraints: [NSLayoutConstraint] = []
        for view in [pdf, image, textScroll] as [NSView] {
            constraints += [
                view.topAnchor.constraint(equalTo: content.topAnchor),
                view.leadingAnchor.constraint(equalTo: content.leadingAnchor),
                view.trailingAnchor.constraint(equalTo: content.trailingAnchor),
                view.bottomAnchor.constraint(equalTo: controls.topAnchor, constant: -8),
            ]
        }
        constraints += [
            status.centerXAnchor.constraint(equalTo: content.centerXAnchor),
            status.bottomAnchor.constraint(equalTo: controls.topAnchor, constant: -16),
            status.widthAnchor.constraint(lessThanOrEqualTo: content.widthAnchor, constant: -48),
            controls.centerXAnchor.constraint(equalTo: content.centerXAnchor),
            controls.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -8),
        ]
        NSLayoutConstraint.activate(constraints)
        panel.contentView = content
    }
}

private final class PreviewPanel: NSPanel {
    var onClose: () -> Void = {}
    var onStep: (Int) -> Void = { _ in }

    override var canBecomeKey: Bool { true }

    override func sendEvent(_ event: NSEvent) {
        guard event.type == .keyDown,
            event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty
        else {
            super.sendEvent(event)
            return
        }
        switch event.charactersIgnoringModifiers?.utf16.first {
        case 0x1b, 0x20: onClose()
        case UInt16(NSLeftArrowFunctionKey): onStep(-1)
        case UInt16(NSRightArrowFunctionKey): onStep(1)
        default: super.sendEvent(event)
        }
    }
}
