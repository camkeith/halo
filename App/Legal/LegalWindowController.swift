import AppKit
import HaloUI
import SwiftUI

/// The bundled Privacy Policy and Terms, one window each, opened from Settings, Help and onboarding, and the bundled
/// license texts About credits (add-notes-editor D21). Off-Mac links go to the browser and the document says so.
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

    func show(_ document: Document) {
        let window = windows[document] ?? make(document)
        windows[document] = window
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    /// A window of fixed Markdown, for snapshots. It does not open the browser.
    static func makeWindow(markdown: String, title: String) -> NSWindow {
        let document = LegalDocument.parse(markdown)
        return window(title: title, document: document, select: { _ in }, openBrowser: { _ in })
    }

    private func make(_ document: Document) -> NSWindow {
        let markdown =
            document.markdown ?? "# \(document.title)\n\nThis document isn't in this copy of Halo."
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
        let width = HaloTokens.Layout.readingMeasure + HaloTokens.Spacing.xl2 * 2
        let size = NSSize(width: width, height: 640)
        let hosting = NSHostingController(
            rootView: LegalDocumentView(document: document, select: select, openBrowser: openBrowser))
        hosting.sizingOptions = []
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false)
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
