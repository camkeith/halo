import AppKit
import HaloUI
import SwiftUI

/// One window per bundled legal document. Privacy and Terms mark links that open in a browser; bundled notices
/// render as plain text; the bundled license texts About credits render under their title (add-notes-editor D21).
@MainActor
final class LegalWindowController {
    static let shared = LegalWindowController()

    enum Document: String {
        case privacy, terms
        case swiftMarkdownLicense = "swift-markdown-license"
        case cmarkGFMLicense = "cmark-gfm-license"

        var title: String {
            switch self {
            case .privacy: "Privacy Policy"
            case .terms: "Terms of Service"
            case .swiftMarkdownLicense: "swift-markdown License"
            case .cmarkGFMLicense: "cmark-gfm License"
            }
        }

        var resource: String { rawValue }

        /// The document as Markdown: the Legal file itself, or a license's plain text under its title.
        var markdown: String? {
            switch self {
            case .privacy, .terms:
                return LegalBundle.markdown(resource)
            case .swiftMarkdownLicense, .cmarkGFMLicense:
                return LegalBundle.license(resource).map { "# \(title)\n\n\($0)" }
            }
        }
    }

    private var windows: [Document: NSWindow] = [:]
    private var scrolls: [Document: LegalDocumentScroll] = [:]
    private var sparkleNoticeWindow: NSWindow?
    private var thirdPartyNoticesWindow: NSWindow?

    /// Brings the document's window forward and, for a link to a section, scrolls to that heading.
    func show(_ document: Document, anchor: String? = nil) {
        let window = windows[document] ?? make(document)
        windows[document] = window
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
        if let anchor { scrolls[document]?.show(anchor) }
    }

    func showSparkleNotice(_ notice: String) {
        let window = sparkleNoticeWindow ?? Self.makeSparkleNoticeWindow(notice)
        sparkleNoticeWindow = window
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    func showThirdPartyNotices(_ notices: String) {
        let window = thirdPartyNoticesWindow ?? Self.makeThirdPartyNoticesWindow(notices)
        thirdPartyNoticesWindow = window
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    static func makeThirdPartyNoticesWindow(_ notices: String) -> NSWindow {
        window(
            title: AboutSettingsView.thirdPartyNoticesTitle,
            content: PlainTextView(text: notices, label: AboutSettingsView.thirdPartyNoticesTitle)
                .background(HaloTokens.Color.ground.color, ignoresSafeAreaEdges: .all))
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
        return window(title: title, document: document, scroll: nil, select: { _, _ in }, openBrowser: { _ in })
    }

    private func make(_ document: Document) -> NSWindow {
        let markdown =
            document.markdown ?? "# \(document.title)\n\nThis document isn't in this copy of Halo."
        let parsed = LegalDocument.parse(markdown)
        let scroll = LegalDocumentScroll()
        scrolls[document] = scroll
        let window = Self.window(
            title: document.title, document: parsed, scroll: scroll,
            select: { [weak self] name, anchor in
                guard let next = Document(rawValue: name) else { return }
                self?.show(next, anchor: anchor)
            },
            openBrowser: { NSWorkspace.shared.open($0) })
        window.isReleasedWhenClosed = false
        return window
    }

    private static func window(
        title: String, document: LegalDocument, scroll: LegalDocumentScroll?,
        select: @escaping @MainActor (String, String?) -> Void, openBrowser: @escaping @MainActor (URL) -> Void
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

/// Long read-only text. The license texts run to thousands of lines, more than one SwiftUI `Text` can draw; a text view
/// lays out only what is on screen.
private struct PlainTextView: NSViewRepresentable {
    let text: String
    let label: String

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        scroll.drawsBackground = false
        if let view = scroll.documentView as? NSTextView {
            view.isRichText = false
            view.isEditable = false
            view.drawsBackground = false
            view.font = .systemFont(ofSize: HaloTokens.Typography.body.size)
            view.textColor = HaloTokens.Color.ink.nsColor
            view.textContainerInset = NSSize(width: HaloTokens.Spacing.xl2, height: HaloTokens.Spacing.xl2)
            view.setAccessibilityLabel(label)
            view.string = text
        }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {}
}

enum LegalBundle {
    static func markdown(_ name: String) -> String? {
        text(name, extension: "md", folder: "Legal")
    }

    /// A license text from `App/Resources/Acknowledgements/`.
    static func license(_ name: String) -> String? {
        text(name, extension: "txt", folder: "Acknowledgements")
    }

    private static func text(_ name: String, extension ext: String, folder: String) -> String? {
        let candidates = [
            Bundle.main.url(forResource: name, withExtension: ext, subdirectory: "Resources/\(folder)"),
            Bundle.main.url(forResource: name, withExtension: ext, subdirectory: folder),
            Bundle.main.url(forResource: name, withExtension: ext),
        ]
        for case let url? in candidates {
            if let text = try? String(contentsOf: url, encoding: .utf8) { return text }
        }
        return nil
    }
}
