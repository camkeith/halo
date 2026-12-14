import SwiftUI

/// The notch dial (design.md 6.3). Hover comes from the body panel's tracking area.
public struct DialView: View {
    public var model: DialModel
    public var onAction: (String) -> Void

    public init(model: DialModel, onAction: @escaping (String) -> Void = { _ in }) {
        self.model = model
        self.onAction = onAction
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: HaloTokens.Spacing.sm) {
            status
            textBlock
            controls
            if model.showsHallmark {
                HallmarkView(text: model.hallmark)
            }
        }
        .padding(HaloTokens.Spacing.md)
        .frame(width: BodyWidth.dialNeed, height: model.bodyHeight, alignment: .top)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Halo")
        .accessibilityValue(model.accessibilityValue)
    }

    private var status: some View {
        HStack {
            Text(model.header)
                .haloTextStyle(HaloTokens.Typography.caption)
                .foregroundStyle(HaloTokens.Color.ink2.color)
            Spacer()
        }
        .frame(height: 16)
    }

    @ViewBuilder private var textBlock: some View {
        if model.layout == .capturing {
            Text(model.capturingText)
                .haloTextStyle(HaloTokens.Typography.readingHuman)
                .foregroundStyle((model.transcriptWords.isEmpty ? HaloTokens.Color.ink2 : HaloTokens.Color.ink).color)
                .lineLimit(2)
                .frame(height: 40, alignment: .topLeading)
        } else if model.showsLastText {
            Text(model.lastText.isEmpty ? "Last dictation" : model.lastText)
                .haloTextStyle(HaloTokens.Typography.readingHuman)
                .foregroundStyle(HaloTokens.Color.ink.color)
                .lineLimit(2)
                .frame(height: 40, alignment: .topLeading)
        } else {
            Text(model.hint)
                .haloTextStyle(HaloTokens.Typography.readingHuman)
                .foregroundStyle(HaloTokens.Color.ink2.color)
                .frame(height: 40, alignment: .topLeading)
        }
    }

    private var controls: some View {
        HStack(spacing: HaloTokens.Spacing.xs) {
            ForEach(model.controls) { control in
                DialButton(
                    control: control, forcedHover: model.hoveredID == control.id,
                    increaseContrast: model.increaseContrast
                ) { onAction(control.id) }
            }
        }
        .frame(height: 28, alignment: .center)
    }
}

/// One dial control: an icon button with its glyph, or a short word, with the help sentence as its tag and VoiceOver
/// label. Hover steps the fill and turns the label ink, never gold and never scaled (spec "Dial button hover").
struct DialButton: View {
    let control: DialControl
    /// A hover fixed by the model, for snapshots.
    let forcedHover: Bool
    let increaseContrast: Bool
    let action: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pointerInside = false

    private var hovered: Bool { forcedHover || pointerInside }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: HaloTokens.Radius.md)
        Button(action: action) {
            label
                .foregroundStyle((hovered ? HaloTokens.Color.ink : HaloTokens.Color.ink2).color)
                .padding(.horizontal, control.labelled ? HaloTokens.Spacing.sm : 0)
                .frame(minWidth: 28, minHeight: 28, maxHeight: 28)
                .background(shape.fill((hovered ? HaloTokens.Color.sidebarSelection : HaloTokens.Color.sunken).color))
                .overlay {
                    if increaseContrast { shape.strokeBorder(HaloTokens.Color.border.color, lineWidth: 1) }
                }
                .contentShape(shape)
        }
        .buttonStyle(.plain)
        .onHover { inside in
            withAnimation(.easeOut(duration: reduceMotion ? 0 : HaloTokens.Motion.quick)) { pointerInside = inside }
        }
        .help(control.help)
        .accessibilityLabel(control.help)
    }

    @ViewBuilder private var label: some View {
        if !control.labelled, let symbol = control.symbol {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .medium))
                .accessibilityHidden(true)
        } else {
            Text(control.title)
                .font(.system(size: 11, weight: .medium))
                .lineLimit(1)
                .fixedSize()
        }
    }
}

/// One notice under the notch (design.md 6.4). Never gold.
public struct IslandNoticeView: View {
    public var kind: NoticeKind
    public var actionTitle: String
    public var title: String?
    public var onAction: () -> Void

    public init(
        kind: NoticeKind, actionTitle: String, title: String? = nil, onAction: @escaping () -> Void = {}
    ) {
        self.kind = kind
        self.actionTitle = actionTitle
        self.title = title
        self.onAction = onAction
    }

    public var body: some View {
        HStack(spacing: HaloTokens.Spacing.sm) {
            Image(systemName: symbol)
                .foregroundStyle(tint)
            VStack(alignment: .leading, spacing: 0) {
                // Two lines fit the notice's height, so a learning notice is read whole, not truncated.
                Text(title ?? kind.title)
                    .haloTextStyle(HaloTokens.Typography.label)
                    .foregroundStyle(HaloTokens.Color.ink.color)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: HaloTokens.Spacing.sm)
            NoticeActionButton(title: actionTitle, action: onAction)
        }
        .padding(HaloTokens.Spacing.md)
        .frame(width: width, height: BodyWidth.noticeHeight, alignment: .leading)
    }

    /// The measured need, or the whole notice body when the title is longer than the one measured.
    private var width: CGFloat {
        guard let title, title.count > kind.title.count else { return kind.need }
        return BodyWidth.noticeFloor
    }

    private var symbol: String {
        switch kind {
        case .couldNotType, .microphone, .heardNothing: "exclamationmark.triangle.fill"
        case .transcriptionFailed: "xmark.octagon.fill"
        case .noField, .accessibility: "info.circle.fill"
        }
    }

    private var tint: Color {
        switch kind {
        case .couldNotType, .microphone, .heardNothing: HaloTokens.Color.warning.color
        case .transcriptionFailed: HaloTokens.Color.error.color
        case .noField, .accessibility: HaloTokens.Color.info.color
        }
    }
}

/// A notice's one action: ink on the hull, with the dial's quiet fill step on hover.
private struct NoticeActionButton: View {
    let title: String
    let action: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovering = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: HaloTokens.Radius.md)
        Button(action: action) {
            Text(title)
                .haloTextStyle(HaloTokens.Typography.caption)
                .foregroundStyle(HaloTokens.Color.ink.color)
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, HaloTokens.Spacing.sm)
                .frame(minHeight: 22)
                .background(shape.fill(hovering ? HaloTokens.Color.sidebarSelection.color : .clear))
                .contentShape(shape)
        }
        .buttonStyle(.plain)
        .onHover { inside in
            withAnimation(.easeOut(duration: reduceMotion ? 0 : HaloTokens.Motion.quick)) { hovering = inside }
        }
    }
}

/// Dial or notice hosted in the body panel.
public struct IslandBodyView: View {
    public enum Content: Equatable {
        case dial(DialModel)
        case notice(NoticeKind, String, String)
    }

    public var content: Content
    public var onAction: (String) -> Void

    public init(content: Content, onAction: @escaping (String) -> Void = { _ in }) {
        self.content = content
        self.onAction = onAction
    }

    public var body: some View {
        switch content {
        case .dial(let model):
            DialView(model: model, onAction: onAction)
        case .notice(let kind, let title, let action):
            IslandNoticeView(kind: kind, actionTitle: action, title: title) { onAction("notice") }
        }
    }
}
