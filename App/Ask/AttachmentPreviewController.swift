import AppKit
import HaloData
import PDFKit

/// A sent PDF is decrypted on demand and goes straight to PDFKit, never to a file URL.
final class AttachmentPreviewController: NSObject, NSWindowDelegate {
    struct Item {
        let hash: String
        let name: String
    }

    private let store: LocalStore
    private var panel: PreviewPanel?
    private weak var anchor: NSView?
    private var items: [Item] = []
    private var index = 0
    private var load: Task<Void, Never>?
    private let pdf = PDFView()
    private let status = NSTextField(labelWithString: "")
    private let position = NSTextField(labelWithString: "")
    private lazy var previous = NSButton(title: "Previous", target: self, action: #selector(goBack))
    private lazy var next = NSButton(title: "Next", target: self, action: #selector(goForward))

    init(store: LocalStore) { self.store = store }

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
        pdf.document = nil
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

    private func step(_ delta: Int) {
        guard items.indices.contains(index + delta) else { return }
        index += delta
        render()
    }

    private func render() {
        load?.cancel()
        let item = items[index]
        panel?.title = item.name
        position.stringValue = "\(index + 1) of \(items.count)"
        previous.isEnabled = index > 0
        next.isEnabled = index + 1 < items.count
        pdf.document = nil
        status.stringValue = "Opening PDF…"
        status.isHidden = false
        load = Task { [weak self, store] in
            let data = try? await store.blobData(hash: item.hash)
            guard !Task.isCancelled, let self else { return }
            let document = data.flatMap(PDFDocument.init(data:))
            if let document, document.pageCount > 0 {
                pdf.document = document
                status.isHidden = true
            } else {
                status.stringValue = "Couldn’t open this PDF."
            }
        }
    }

    private func installContent(in panel: NSPanel) {
        let content = NSView()
        let controls = NSStackView(views: [previous, position, next])
        controls.spacing = 12
        pdf.autoScales = true
        for view in [pdf, status, controls] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }
        NSLayoutConstraint.activate([
            pdf.topAnchor.constraint(equalTo: content.topAnchor),
            pdf.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            pdf.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            pdf.bottomAnchor.constraint(equalTo: controls.topAnchor, constant: -8),
            status.centerXAnchor.constraint(equalTo: pdf.centerXAnchor),
            status.centerYAnchor.constraint(equalTo: pdf.centerYAnchor),
            controls.centerXAnchor.constraint(equalTo: content.centerXAnchor),
            controls.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -8),
        ])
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
