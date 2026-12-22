import AppKit
import SwiftUI

/// One attachment card's values (composer spec R2.7). The App fills it from a draft or a sent version's blob.
public struct AskCardInput: Identifiable, Equatable {
    public enum Kind: Equatable, Sendable {
        /// 64 × 64, the image itself.
        case image
        /// 216 × 64: a 48 pt thumbnail, the name and "PDF · 14 pages".
        case file
        /// 216 × 64: "Pasted text", its first line and its word count.
        case pasted
    }

    public var id: String
    public var kind: Kind
    /// The file's name; "Pasted text" for a paste.
    public var name: String
    /// The kind in words: "PDF", "Markdown", "Image".
    public var typeName: String
    /// "14 pages", "11 lines"; nil when there is nothing to add.
    public var detail: String?
    /// A pasted text's first line.
    public var firstLine: String?
    /// A pasted text's words.
    public var wordCount: Int?
    /// The kind can't be read: the card stays and says so.
    public var unreadable: Bool
    /// The kind symbol, drawn while there is no thumbnail.
    public var symbol: String
    public var thumbnail: NSImage?

    public init(
        id: String, kind: Kind, name: String, typeName: String, detail: String? = nil, firstLine: String? = nil,
        wordCount: Int? = nil, unreadable: Bool = false, symbol: String = "doc", thumbnail: NSImage? = nil
    ) {
        self.id = id
        self.kind = kind
        self.name = name
        self.typeName = typeName
        self.detail = detail
        self.firstLine = firstLine
        self.wordCount = wordCount
        self.unreadable = unreadable
        self.symbol = symbol
        self.thumbnail = thumbnail
    }

    public static func == (lhs: AskCardInput, rhs: AskCardInput) -> Bool {
        lhs.id == rhs.id && lhs.kind == rhs.kind && lhs.name == rhs.name && lhs.typeName == rhs.typeName
            && lhs.detail == rhs.detail && lhs.firstLine == rhs.firstLine && lhs.wordCount == rhs.wordCount
            && lhs.unreadable == rhs.unreadable && lhs.symbol == rhs.symbol && lhs.thumbnail === rhs.thumbnail
    }

    static let unreadableLine = "Can't read this kind of file"

    /// "214 words".
    var wordsText: String {
        let count = wordCount ?? 0
        return "\(count.formatted()) \(count == 1 ? "word" : "words")"
    }

    /// The meta line: "PDF · 14 pages", "214 words", or the unreadable sentence.
    public var meta: String {
        if unreadable { return Self.unreadableLine }
        if kind == .pasted { return wordsText }
        guard let detail else { return typeName }
        return "\(typeName) · \(detail)"
    }

    /// "Attachment, Q3 plan.pdf, PDF, 14 pages" or "Pasted text, 214 words, starts: {first line}" (R2.10).
    public var accessibilityLabel: String {
        if kind == .pasted {
            let start = firstLine.map { ", starts: \($0)" } ?? ""
            return "Pasted text, \(wordsText)\(start)"
        }
        var parts = ["Attachment", name, typeName]
        if unreadable {
            parts.append(Self.unreadableLine)
        } else if let detail {
            parts.append(detail)
        }
        return parts.joined(separator: ", ")
    }

    /// The card's frame, fixed before any thumbnail arrives (R2.8).
    public var size: CGSize {
        kind == .image ? CGSize(width: 64, height: 64) : CGSize(width: 216, height: 64)
    }
}

/// Preview and Remove for a card (two sibling buttons, never a button inside a button).
public struct AskCardActions {
    public var preview: @MainActor (String) -> Void
    public var remove: @MainActor (String) -> Void
    public var anchoredPreview: (@MainActor (String, NSView) -> Void)?
    public var anchoredPreviewIDs: Set<String>

    public init(
        preview: @escaping @MainActor (String) -> Void = { _ in },
        remove: @escaping @MainActor (String) -> Void = { _ in },
        anchoredPreview: (@MainActor (String, NSView) -> Void)? = nil,
        anchoredPreviewIDs: Set<String> = []
    ) {
        self.preview = preview
        self.remove = remove
        self.anchoredPreview = anchoredPreview
        self.anchoredPreviewIDs = anchoredPreviewIDs
    }
}

/// Cuts a name to whole words within a number of lines (NO TRUNCATION: never mid-word, the full name stays in the
/// tooltip and VoiceOver). A single word longer than the space is cut by characters, the one case with no boundary.
enum AskCardText {
    static func fit(_ text: String, width: CGFloat, lines: Int, font: NSFont, lineHeight: CGFloat) -> String {
        let limit = CGFloat(lines) * lineHeight + 0.5
        func fits(_ candidate: String) -> Bool {
            let rect = (candidate as NSString).boundingRect(
                with: NSSize(width: width, height: .greatestFiniteMagnitude),
                options: [.usesLineFragmentOrigin], attributes: [.font: font, .paragraphStyle: paragraph(lineHeight)])
            return rect.height <= limit
        }
        if fits(text) { return text }
        var ends: [String.Index] = []
        text.enumerateSubstrings(in: text.startIndex..., options: [.byWords, .substringNotRequired]) { _, range, _, _ in
            ends.append(range.upperBound)
        }
        for end in ends.reversed() {
            let candidate = text[..<end].trimmingCharacters(in: .whitespaces) + "…"
            if fits(candidate) { return candidate }
        }
        var cut = text
        while !cut.isEmpty, !fits(cut + "…") { cut.removeLast() }
        return cut + "…"
    }

    static func paragraph(_ lineHeight: CGFloat) -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.minimumLineHeight = lineHeight
        style.maximumLineHeight = lineHeight
        style.lineBreakMode = .byWordWrapping
        return style
    }
}

/// One attachment card (composer spec R2.7): a Preview button (the body) and, in the composer, a Remove badge beside
/// it at the top trailing corner on hover or focus.
public struct AskPreviewCard: View {
    let card: AskCardInput
    let removable: Bool
    let appearance: AskAppearance
    let actions: AskCardActions
    @State private var hovering = false
    /// The anchored control's step on a panel, where it draws no wash (`AskWash.cardStep`).
    @State private var controlStep = 0.0
    /// The anchored control's keyboard focus, for Increase Contrast's focused edge.
    @State private var controlFocused = false
    @Environment(\.askCardOnPanel) private var onPanel
    @FocusState private var focused: Focus?

    @AccessibilityFocusState private var accessibilityFocus: Focus?

    private enum Focus: Hashable { case body, remove }

    /// The room above and after a removable card for its Remove badge, which overhangs the corner by this much.
    static let badgeRoom: CGFloat = 6

    /// The text column's width inside a 216 card: 8 padding, 48 thumbnail, 8 gap, 8 padding.
    static let textWidth: CGFloat = 216 - 8 - 48 - 8 - 8

    public init(
        card: AskCardInput, removable: Bool, appearance: AskAppearance = AskAppearance(), actions: AskCardActions
    ) {
        self.card = card
        self.removable = removable
        self.appearance = appearance
        self.actions = actions
    }

    public var body: some View {
        ZStack(alignment: .topTrailing) {
            if let preview = actions.anchoredPreview, actions.anchoredPreviewIDs.contains(card.id) {
                cardFace.accessibilityHidden(true).overlay {
                    AskPressControl(
                        label: card.accessibilityLabel, activateFrom: { preview(card.id, $0) },
                        hint: "Opens a preview", radius: HaloTokens.Radius.xl, cardStep: { controlStep = $0 },
                        cardFocus: { controlFocused = $0 }
                    )
                    .help(tooltip)
                }
            } else {
                previewButton
            }

            if removable {
                removeButton
            }
        }
        .padding(.top, removable ? Self.badgeRoom : 0)
        .padding(.trailing, removable ? Self.badgeRoom : 0)
        .focusEffectDisabled()
        .pointerStyle(.link)
        .onHover { inside in
            withAnimation(appearance.animation(inside ? HaloTokens.Motion.hoverIn : HaloTokens.Motion.hoverOut)) {
                hovering = inside
            }
        }
    }

    private var cardFace: some View {
        content
            .frame(width: card.size.width, height: card.size.height, alignment: .leading)
            // A soft step on hover, the full step with keyboard focus (D41): toward `sunken` on ground, back toward
            // `surface` on a panel. Increase Contrast's edge is drawn inside, so a clipping strip never cuts it.
            .askCardBackground(
                appearance, step: max(focused == .body ? 1 : hovering ? AskWash.hover : 0, controlStep),
                focused: focused == .body || controlFocused
            )
            .contentShape(RoundedRectangle(cornerRadius: HaloTokens.Radius.xl))
    }

    private var previewButton: some View {
        Button {
            actions.preview(card.id)
        } label: {
            cardFace
        }
        .buttonStyle(.plain)
        .focused($focused, equals: .body)
        .accessibilityFocused($accessibilityFocus, equals: .body)
        .preference(key: AskRowFocusKey.self, value: focused != nil || accessibilityFocus != nil)
        .help(tooltip)
        .accessibilityLabel(card.accessibilityLabel)
        .accessibilityHint(card.kind == .pasted ? "Opens the text to edit" : "Opens a preview")
        .accessibilityActions {
            if removable {
                Button("Remove") { actions.remove(card.id) }
            }
        }
    }

    private var removeButton: some View {
        Button {
            actions.remove(card.id)
        } label: {
            Image(systemName: "xmark")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(HaloTokens.Color.onGraphite.color)
                .frame(width: 20, height: 20)
                .background(Circle().fill(HaloTokens.Color.graphite.color))
        }
        .buttonStyle(.plain)
        .focused($focused, equals: .remove)
        .accessibilityFocused($accessibilityFocus, equals: .remove)
        .offset(x: Self.badgeRoom, y: -Self.badgeRoom)
        .opacity(hovering || focused != nil ? 1 : 0)
        .help("Remove")
        .accessibilityLabel("Remove \(card.kind == .pasted ? "pasted text" : card.name)")
    }

    private var tooltip: String {
        card.kind == .pasted ? (card.firstLine ?? "Pasted text") : card.name
    }

    @ViewBuilder private var content: some View {
        switch card.kind {
        case .image:
            thumbnail(size: 64, radius: HaloTokens.Radius.xl)
        case .file, .pasted:
            HStack(spacing: 8) {
                thumbnail(size: 48, radius: HaloTokens.Radius.lg)
                VStack(alignment: .leading, spacing: 0) {
                    if card.kind == .pasted {
                        Text("Pasted text")
                            .haloTextStyle(HaloTokens.Typography.headline)
                            .foregroundStyle(HaloTokens.Color.ink.color)
                            .lineLimit(1)
                        if let line = card.firstLine {
                            Text(line)
                                .haloTextStyle(HaloTokens.Typography.callout)
                                .foregroundStyle(HaloTokens.Color.ink2.color)
                                .lineLimit(1)
                        }
                    } else {
                        Text(fittedName)
                            .haloTextStyle(HaloTokens.Typography.body)
                            .foregroundStyle(HaloTokens.Color.ink.color)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Text(card.meta)
                        .haloTextStyle(HaloTokens.Typography.monoMeta)
                        .foregroundStyle((card.unreadable ? HaloTokens.Color.error : HaloTokens.Color.ink3).color)
                        .lineLimit(card.unreadable ? 2 : 1)
                }
                .frame(width: Self.textWidth, alignment: .leading)
            }
            .padding(8)
        }
    }

    private var fittedName: String {
        let lines = card.unreadable ? 1 : 2
        return AskCardText.fit(
            card.name, width: Self.textWidth, lines: lines, font: .systemFont(ofSize: 13), lineHeight: 16)
    }

    private func thumbnail(size: CGFloat, radius: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius)
        return ZStack {
            shape.fill(AskCardBackground.well(onPanel: onPanel).color)
            if let image = card.thumbnail {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: size, height: size)
                    .clipped()
            } else {
                Image(systemName: card.symbol)
                    .font(.system(size: 16))
                    .foregroundStyle(HaloTokens.Color.ink2.color)
            }
        }
        .frame(width: size, height: size)
        .clipShape(shape)
        .accessibilityHidden(true)
    }
}
