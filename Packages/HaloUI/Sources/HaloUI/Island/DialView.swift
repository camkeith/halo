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
            Text(model.layout == .rest ? "Last dictation" : model.stateLabel)
                .haloTextStyle(HaloTokens.Typography.caption)
                .foregroundStyle(HaloTokens.Color.ink2.color)
            Spacer()
        }
        .frame(height: 16)
    }

    @ViewBuilder private var textBlock: some View {
        if model.layout == .capturing {
            Text(model.transcript(maxWords: 12))
                .haloTextStyle(HaloTokens.Typography.readingHuman)
                .foregroundStyle(HaloTokens.Color.ink.color)
                .lineLimit(2)
                .frame(height: 40, alignment: .topLeading)
        } else if model.showsLastText {
            Text(model.lastText.isEmpty ? "Last dictation" : model.lastText)
                .haloTextStyle(HaloTokens.Typography.readingHuman)
                .foregroundStyle(HaloTokens.Color.ink.color)
                .lineLimit(2)
                .frame(height: 40, alignment: .topLeading)
        } else {
            Text("Hold \(model.chord) to dictate")
                .haloTextStyle(HaloTokens.Typography.readingHuman)
                .foregroundStyle(HaloTokens.Color.ink2.color)
                .frame(height: 40, alignment: .topLeading)
        }
    }

    private var controls: some View {
        HStack(spacing: HaloTokens.Spacing.xs) {
            ForEach(model.controls) { control in
                button(control)
            }
        }
        .frame(height: 28, alignment: .center)
    }

    private func button(_ control: DialControl) -> some View {
        let hovered = model.hoveredID == control.id
        return Button(control.help) { onAction(control.id) }
            .buttonStyle(.plain)
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle((hovered && !control.labelled ? HaloTokens.Color.ink : HaloTokens.Color.ink2).color)
            .padding(.horizontal, control.labelled ? HaloTokens.Spacing.sm : HaloTokens.Spacing.xs)
            .frame(height: 28)
            .background(
                RoundedRectangle(cornerRadius: HaloTokens.Radius.md)
                    .fill(
                        (hovered && !control.labelled ? HaloTokens.Color.sidebarSelection : HaloTokens.Color.sunken)
                            .color)
            )
            .overlay {
                if model.increaseContrast && !control.labelled {
                    RoundedRectangle(cornerRadius: HaloTokens.Radius.md)
                        .strokeBorder(HaloTokens.Color.border.color, lineWidth: 1)
                }
            }
            .help(control.help)
            .accessibilityLabel(control.help)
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
        IslandNoticeContent(kind: kind, actionTitle: actionTitle, title: title, onAction: onAction)
            .frame(width: width, height: BodyWidth.noticeHeight, alignment: .leading)
    }

    /// The measured need, or the whole notice body when the title is longer than the one measured.
    private var width: CGFloat {
        guard let title, title.count > kind.title.count else { return kind.need }
        return BodyWidth.noticeBody(kind: kind)
    }
}

/// A notice's unframed content, so a test can measure what `NoticeKind.need` must hold
/// (fix-secure-field-history D5).
struct IslandNoticeContent: View {
    var kind: NoticeKind
    var actionTitle: String
    var title: String? = nil
    var onAction: () -> Void = {}

    var body: some View {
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
            Button(actionTitle, action: onAction)
                .buttonStyle(.plain)
                .haloTextStyle(HaloTokens.Typography.caption)
                .foregroundStyle(HaloTokens.Color.ink.color)
        }
        .padding(HaloTokens.Spacing.md)
    }

    private var symbol: String {
        switch kind {
        case .couldNotType, .microphone, .heardNothing: "exclamationmark.triangle.fill"
        case .transcriptionFailed: "xmark.octagon.fill"
        case .noField, .accessibility: "info.circle.fill"
        case .secureField: "lock.fill"
        }
    }

    private var tint: Color {
        switch kind {
        case .couldNotType, .microphone, .heardNothing, .secureField: HaloTokens.Color.warning.color
        case .transcriptionFailed: HaloTokens.Color.error.color
        case .noField, .accessibility: HaloTokens.Color.info.color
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
