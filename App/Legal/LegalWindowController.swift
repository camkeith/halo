import AppKit
import HaloUI
import SwiftUI

/// One window per bundled legal document. Privacy and Terms mark links that open in a browser; bundled notices
/// render as plain text.
@MainActor
final class LegalWindowController {
    static let shared = LegalWindowController()

    enum Document: String {
        case privacy, terms

        var title: String {
            switch self {
            case .privacy: "Privacy Policy"
            case .terms: "Terms of Service"
            }
        }

        var resource: String { rawValue }
    }

    private var windows: [Document: NSWindow] = [:]
    private var sparkleNoticeWindow: NSWindow?

    func show(_ document: Document) {
        let window = windows[document] ?? make(document)
        windows[document] = window
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    func showSparkleNotice(_ notice: String) {
        let window = sparkleNoticeWindow ?? Self.makeSparkleNoticeWindow(notice)
        sparkleNoticeWindow = window
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    static func makeSparkleNoticeWindow(_ notice: String) -> NSWindow {
        let title = AboutSettingsView.sparkleNoticeTitle
        return window(
            title: title,
            content: ScrollView {
                VStack(alignment: .leading, spacing: HaloTokens.Spacing.md) {
                    Text(title)
                        .haloTextStyle(HaloTokens.Typography.titleEmpty)
                        .accessibilityAddTraits(.isHeader)
                    Text(verbatim: notice)
                        .haloTextStyle(HaloTokens.Typography.body)
                        .textSelection(.enabled)
                }
                .foregroundStyle(HaloTokens.Color.ink.color)
                .frame(maxWidth: HaloTokens.Layout.readingMeasure, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(HaloTokens.Spacing.xl2)
            }
            .background(HaloTokens.Color.ground.color, ignoresSafeAreaEdges: .all))
    }

    /// A window of fixed Markdown, for snapshots. It does not open the browser.
    static func makeWindow(markdown: String, title: String) -> NSWindow {
        let document = LegalDocument.parse(markdown)
        return window(title: title, document: document, select: { _ in }, openBrowser: { _ in })
    }

    private func make(_ document: Document) -> NSWindow {
        let markdown =
            LegalBundle.markdown(document.resource)
            ?? "# \(document.title)\n\nThis document isn't in this copy of Halo."
        let parsed = LegalDocument.parse(markdown)
        let window = Self.window(
            title: document.title, document: parsed,
            select: { [weak self] name in
                guard let next = Document(rawValue: name) else { return }
                self?.show(next)
            },
            openBrowser: { NSWorkspace.shared.open($0) })
        window.isReleasedWhenClosed = false
        return window
    }

    private static func window(
        title: String, document: LegalDocument, select: @escaping @MainActor (String) -> Void,
        openBrowser: @escaping @MainActor (URL) -> Void
    ) -> NSWindow {
        window(title: title, content: LegalDocumentView(document: document, select: select, openBrowser: openBrowser))
    }

    private static func window(title: String, content: some View) -> NSWindow {
        let width = HaloTokens.Layout.readingMeasure + HaloTokens.Spacing.xl2 * 2
        let size = NSSize(width: width, height: 640)
        let window = ToastContentWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false)
        let hosting = NSHostingController(
            rootView: window.contentWithToast(content))
        hosting.sizingOptions = []
        window.title = title
        window.contentViewController = hosting
        window.setContentSize(size)
        window.contentMinSize = NSSize(width: 480, height: 360)
        window.titlebarAppearsTransparent = true
        // A window created in code is released on close. Releasing the Privacy Policy window
        // while AppKit finishes the close crashes, so Terms never opens in a snapshot run.
        window.isReleasedWhenClosed = false
        window.center()
        return window
    }
}

enum LegalBundle {
    static func markdown(_ name: String) -> String? {
        let candidates = [
            Bundle.main.url(forResource: name, withExtension: "md", subdirectory: "Resources/Legal"),
            Bundle.main.url(forResource: name, withExtension: "md", subdirectory: "Legal"),
            Bundle.main.url(forResource: name, withExtension: "md"),
        ]
        for case let url? in candidates {
            if let text = try? String(contentsOf: url, encoding: .utf8) { return text }
        }
        return nil
    }
}
