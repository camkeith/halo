import SwiftUI

/// The bundled Privacy Policy or Terms, in the reading measure, with Touchstone type. A link to the other document
/// stays in Halo. A link with an arrow opens in the browser.
public struct LegalDocumentView: View {
    private let document: LegalDocument
    private let select: @MainActor (String) -> Void
    private let openBrowser: @MainActor (URL) -> Void

    public init(
        document: LegalDocument, select: @escaping @MainActor (String) -> Void = { _ in },
        openBrowser: @escaping @MainActor (URL) -> Void = { _ in }
    ) {
        self.document = document
        self.select = select
        self.openBrowser = openBrowser
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: HaloTokens.Spacing.md) {
                ForEach(document.blocks) { block in
                    blockView(block)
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
            URL(string: "halo-legal://\(name)") ?? URL(string: "halo-legal://privacy")!
        case .browser(let url):
            url
        }
    }

    private func handle(_ url: URL) {
        if url.scheme == "halo-legal" {
            select(url.host ?? "")
            return
        }
        if url.scheme == "https" || url.scheme == "http" {
            openBrowser(url)
        }
    }
}
