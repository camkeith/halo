import AppKit
import SwiftUI

/// A provenance hallmark (DESIGN.md "Shapes", "Elevation & Depth", "Meeting detail"): a 20 pt cartouche with
/// 2 pt chamfered corners, `sunken` fill and a 1 pt debossed inner shadow, holding the 14 pt small mark, an
/// 8 pt gap and the text in Martian Mono `goldInk`. Place first, so no digit sits next to the mark. It lands
/// with the stamp (scale 1.04 to 1.0), or a fade under Reduce Motion.
public struct HallmarkView: View {
    /// `standard` is the full hallmark; `compact` the onboarding plate's ledger line (no mark, wdth 75);
    /// `condensed` the notch's (improve-notch-island D19): the mark kept, the text at wdth 75, so
    /// "on this Mac · Parakeet TDT v2 · 12.40 s" fits the dial's 296 pt column.
    public enum Style: Sendable, Equatable {
        case standard, compact, condensed
    }

    private let text: String
    private let style: Style
    private let help: String?

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var landed = false

    @MainActor private static let darkMark = HaloBrand.smallMark(dark: true)
    @MainActor private static let lightMark = HaloBrand.smallMark(dark: false)

    static let condensedType: TypeStyle = {
        let meta = HaloTokens.Typography.monoMeta
        return TypeStyle(
            face: meta.face, size: meta.size, lineHeight: meta.lineHeight, weight: meta.weight, wght: meta.wght,
            wdth: 75, tracking: meta.tracking, textStyle: meta.textStyle)
    }()

    /// The cartouche's side padding, the mark and the gap after it.
    static let sidePadding = HaloTokens.Spacing.xs + HaloTokens.Spacing.xxs
    /// The small mark's ink, 14 pt tall. The art keeps clear space around it, so the image is drawn larger and only its
    /// ink takes room: the padding and the gap are then the same on both sides.
    static let markInk = CGSize(width: 10, height: 14)
    static let markSide: CGFloat = 18
    static let markGap = HaloTokens.Spacing.sm

    /// `compact` is for the onboarding plate's ledger, whose column (220 pt) is narrower than a full hallmark
    /// (about 249 pt): it leaves out the small mark, since the glossy mark above signs the plate, and sets the
    /// text at Martian Mono's narrowest width, the same face and size, so nothing is truncated or below 11 pt.
    public init(text: String, compact: Bool = false) {
        self.init(text: text, style: compact ? .compact : .standard)
    }

    /// `help` is the help tag and the VoiceOver label when it says more than the visible line (the notch puts
    /// the cleanup model there); nil reads the text.
    public init(text: String, style: Style, help: String? = nil) {
        self.text = text
        self.style = style
        self.help = help
    }

    private var showsMark: Bool { style != .compact }
    private var typeStyle: TypeStyle { style == .standard ? HaloTokens.Typography.monoMeta : Self.condensedType }

    /// The cartouche's width for `text` in `style`: side padding, the mark and its gap when shown, then the text.
    public static func width(text: String, style: Style) -> CGFloat {
        let type = style == .standard ? HaloTokens.Typography.monoMeta : condensedType
        let font = HaloFonts.ctFont(for: type) as NSFont
        let textWidth = ceil((text as NSString).size(withAttributes: [.font: font]).width)
        let mark = style == .compact ? 0 : markInk.width + markGap
        return 2 * sidePadding + mark + textWidth
    }

    public var body: some View {
        HStack(spacing: Self.markGap) {
            if showsMark, let mark = colorScheme == .dark ? Self.darkMark : Self.lightMark {
                Image(nsImage: mark)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: Self.markSide, height: Self.markSide)
                    .frame(width: Self.markInk.width, height: Self.markInk.height)
                    .accessibilityHidden(true)
            }
            Text(text)
                .haloTextStyle(typeStyle)
                .foregroundStyle(HaloTokens.Color.goldInk.color)
                .lineLimit(1)
                .fixedSize()
        }
        .padding(.horizontal, Self.sidePadding)
        .frame(height: 20)
        .background {
            ChamferedRectangle(cut: HaloTokens.Radius.xs)
                .fill(
                    HaloTokens.Color.sunken.color
                        .shadow(.inner(color: .black.opacity(0.10), radius: 0, x: 0, y: 1))
                )
        }
        .scaleEffect(landed || reduceMotion ? 1 : 1.04)
        .opacity(landed || !reduceMotion ? 1 : 0)
        .onAppear {
            let duration = reduceMotion ? HaloTokens.Motion.reduceMotionFade : HaloTokens.Motion.stamp
            withAnimation(.easeOut(duration: duration)) { landed = true }
        }
        .modifier(OptionalHelp(text: help))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(help ?? text)
    }
}

/// A help tag only when there is one, so the standard hallmark keeps no tooltip.
private struct OptionalHelp: ViewModifier {
    let text: String?

    func body(content: Content) -> some View {
        if let text { content.help(text) } else { content }
    }
}

/// A rectangle with its corners cut at 45 degrees: the hallmark's stamped-metal shape (DESIGN.md "Shapes").
struct ChamferedRectangle: Shape {
    let cut: CGFloat

    func path(in rect: CGRect) -> Path {
        let c = min(cut, rect.width / 2, rect.height / 2)
        var path = Path()
        path.move(to: CGPoint(x: rect.minX + c, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX - c, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY + c))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - c))
        path.addLine(to: CGPoint(x: rect.maxX - c, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX + c, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY - c))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.minY + c))
        path.closeSubpath()
        return path
    }
}
