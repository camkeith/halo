import SwiftUI

/// Asks a legal document window to scroll to a heading by its anchor. The window's owner keeps one per document and
/// calls `show(_:)` when a `privacy.md#x` or `terms.md#x` link names that document (update-legal-terms, audit round 6,
/// finding 6).
@MainActor @Observable public final class LegalDocumentScroll {
    public struct Request: Sendable, Equatable {
        public var anchor: String
        var serial: Int
    }

    public private(set) var request: Request?
    @ObservationIgnored private var serial = 0

    public init() {}

    /// Scrolls to the heading, again even when it is the same heading as last time.
    public func show(_ anchor: String) {
        serial += 1
        request = Request(anchor: anchor, serial: serial)
    }
}

/// The bundled Privacy Policy or Terms, in the reading measure, with Touchstone type. A link to the other document
/// stays in Halo, and a link to a section scrolls to its heading. A link with an arrow opens in the browser.
public struct LegalDocumentView: View {
    private let document: LegalDocument
    private let scroll: LegalDocumentScroll?
    private let select: @MainActor (String, String?) -> Void
    private let openBrowser: @MainActor (URL) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// `select` receives the document name and the heading anchor, if the link names one.
    public init(
        document: LegalDocument, scroll: LegalDocumentScroll? = nil,
        select: @escaping @MainActor (String, String?) -> Void = { _, _ in },
        openBrowser: @escaping @MainActor (URL) -> Void = { _ in }
    ) {
        self.document = document
        self.scroll = scroll
        self.select = select
        self.openBrowser = openBrowser
    }

    public var body: some View {
        ScrollViewReader { proxy in
            content
                .task(id: scroll?.request) {
                    guard let anchor = scroll?.request?.anchor else { return }
                    // Let a window that was just made lay out before it scrolls.
                    await Task.yield()
                    withAnimation(reduceMotion ? nil : .easeOut(duration: HaloTokens.Motion.hold)) {
                        proxy.scrollTo(anchor, anchor: .top)
                    }
                }
        }
    }

    /// Each block's scroll id: a heading's anchor, or `#` and the block's index, which no anchor contains.
    static func scrollID(_ block: LegalDocument.Block) -> String {
        block.anchor ?? "#\(block.id)"
    }

    private var content: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: HaloTokens.Spacing.md) {
                ForEach(document.blocks) { block in
                    blockView(block).id(Self.scrollID(block))
                }
                Text(Self.browserLine)
                    .haloTextStyle(HaloTokens.Typography.caption)
                    .foregroundStyle(HaloTokens.Color.ink3.color)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, HaloTokens.Spacing.lg)
            }
            .frame(maxWidth: HaloTokens.Layout.readingMeasure, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(HaloTokens.Spacing.xl2)
        }
        .scrollContentBackground(.hidden)
        .background(HaloTokens.Color.ground.color, ignoresSafeAreaEdges: .all)
        .environment(
            \.openURL,
            OpenURLAction { url in
                handle(url)
                return .handled
            })
    }

    public static let browserLine = "A link with an arrow opens in your browser. Privacy Policy and Terms stay in Halo."

    @ViewBuilder private func blockView(_ block: LegalDocument.Block) -> some View {
        let text = Text(attributed(block.inlines)).fixedSize(horizontal: false, vertical: true)
        let styled: AnyView =
            switch block.kind {
            case .heading(1):
                AnyView(
                    text.haloTextStyle(HaloTokens.Typography.titleEmpty).foregroundStyle(HaloTokens.Color.ink.color))
            case .heading:
                AnyView(
                    text.haloTextStyle(HaloTokens.Typography.titlePane).foregroundStyle(HaloTokens.Color.ink.color)
                        .padding(.top, HaloTokens.Spacing.sm))
            case .paragraph:
                AnyView(text.haloTextStyle(HaloTokens.Typography.body).foregroundStyle(HaloTokens.Color.ink.color))
            case .bullet:
                AnyView(
                    HStack(alignment: .firstTextBaseline, spacing: HaloTokens.Spacing.sm) {
                        Text("•").haloTextStyle(HaloTokens.Typography.body)
                            .foregroundStyle(HaloTokens.Color.ink2.color)
                        text.haloTextStyle(HaloTokens.Typography.body).foregroundStyle(HaloTokens.Color.ink.color)
                    })
            }
        if leaves(block) {
            styled.accessibilityHint("Opens in your browser")
        } else {
            styled
        }
    }

    private func leaves(_ block: LegalDocument.Block) -> Bool {
        block.inlines.contains { inline in
            if case .link(let link) = inline.style { return link.opensInBrowser }
            return false
        }
    }

    private func attributed(_ inlines: [LegalDocument.Inline]) -> AttributedString {
        var result = AttributedString()
        for inline in inlines {
            var piece = AttributedString(inline.text)
            switch inline.style {
            case .plain:
                break
            case .strong:
                piece.inlinePresentationIntent = .stronglyEmphasized
            case .link(let link):
                if link.opensInBrowser {
                    piece = AttributedString(inline.text + " \u{2197}")
                }
                piece.link = url(for: link)
                // Ink with an underline. Links are never gold, and never the accent.
                piece.foregroundColor = HaloTokens.Color.ink.color
                piece.underlineStyle = .single
            }
            result.append(piece)
        }
        return result
    }

    private func url(for link: LegalDocument.Link) -> URL {
        switch link.target {
        case .document(let name):
            URL(string: "halo-legal://\(name)" + (link.anchor.map { "#\($0)" } ?? ""))
                ?? URL(string: "halo-legal://privacy")!
        case .browser(let url):
            url
        }
    }

    private func handle(_ url: URL) {
        if url.scheme == "halo-legal" {
            select(url.host ?? "", url.fragment)
            return
        }
        if url.scheme == "https" || url.scheme == "http" {
            openBrowser(url)
        }
    }
}
