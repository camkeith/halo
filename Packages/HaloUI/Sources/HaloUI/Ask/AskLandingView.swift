import AppKit
import SwiftUI

public struct AskLandingState: Sendable {
    public enum Kind: CaseIterable, Sendable {
        case meetings, notes, dictations

        fileprivate var name: String {
            switch self {
            case .meetings: "meetings"
            case .notes: "notes"
            case .dictations: "dictations"
            }
        }
    }

    public let kinds: Set<Kind>
    public let hasLibraryItems: Bool
    /// The dictation key's name; nil while VoiceOver reserves the chosen Control and Option key.
    public let dictationKey: String?
    public let starters: [String]
    public let chats: [AskChatRowInput]

    public init(
        kinds: Set<Kind>, hasLibraryItems: Bool, dictationKey: String?,
        starters: [String], chats: [AskChatRowInput]
    ) {
        self.kinds = kinds
        self.hasLibraryItems = hasLibraryItems
        self.dictationKey = dictationKey
        self.starters = starters
        self.chats = chats
    }

    public var introduction: String {
        let names = Kind.allCases.filter { kinds.contains($0) }.map(\.name)
        guard hasLibraryItems, let last = names.last else {
            guard let dictationKey else {
                return "Ask answers from what Halo keeps. Dictate anywhere, and it shows up here."
            }
            return
                "Ask answers from what Halo keeps. Dictate anywhere by holding \(dictationKey), and it shows up here."
        }
        let sources = names.count == 1 ? last : names.dropLast().joined(separator: ", ") + " and " + last
        return "Ask reads your \(sources) on this Mac."
    }

    public var visibleStarters: [String] { hasLibraryItems ? Array(starters.prefix(3)) : [] }
    public var recent: [AskChatRowInput] { Array(AskChatRowInput.newestFirst(chats).prefix(5)) }

    public func greeting(now: Date, calendar: Calendar) -> String {
        switch calendar.component(.hour, from: now) {
        case ..<12: "Good morning"
        case ..<18: "Good afternoon"
        default: "Good evening"
        }
    }

    public static func greetingTop(detailHeight: CGFloat) -> CGFloat { max(72, detailHeight * 0.28) }
    public static func fadeDuration(appearance: AskAppearance) -> Double {
        appearance.reduceMotion ? 0 : HaloTokens.Motion.reduceMotionFade
    }
}

/// The host owns the composer and its focus. A starter replaces the draft through `fillStarter` without sending.
/// Keep the landing mounted during the first send and set `leaving` to fade its content without moving the composer.
public struct AskLandingView<Composer: View>: View {
    private let state: AskLandingState
    private let appearance: AskAppearance
    private let leaving: Bool
    private let format: AskTimeFormat
    private let now: Date
    private let shortcut: AskLandingShortcut?
    private let fillStarter: (String) -> Void
    private let openChat: (String) -> Void
    private let showAll: (() -> Void)?
    private let composer: Composer

    public init(
        state: AskLandingState, appearance: AskAppearance, leaving: Bool = false,
        format: AskTimeFormat = AskTimeFormat(), now: Date = .now,
        shortcut: AskLandingShortcut? = nil, fillStarter: @escaping (String) -> Void,
        openChat: @escaping (String) -> Void, showAll: (() -> Void)?,
        @ViewBuilder composer: () -> Composer
    ) {
        self.state = state
        self.appearance = appearance
        self.leaving = leaving
        self.format = format
        self.now = now
        self.shortcut = shortcut
        self.fillStarter = fillStarter
        self.openChat = openChat
        self.showAll = showAll
        self.composer = composer()
    }

    public var body: some View {
        GeometryReader { viewport in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    fading {
                        VStack(alignment: .leading, spacing: HaloTokens.Spacing.sm) {
                            Text(state.greeting(now: now, calendar: format.calendar))
                                .haloTextStyle(HaloTokens.Typography.titleEmpty)
                                .foregroundStyle(HaloTokens.Color.ink.color)
                                .accessibilityAddTraits(.isHeader)
                            Text(state.introduction)
                                .haloTextStyle(HaloTokens.Typography.body)
                                .foregroundStyle(HaloTokens.Color.ink2.color)
                        }
                        .padding(.bottom, HaloTokens.Spacing.xl2)
                    }
                    composer
                    fading {
                        VStack(alignment: .leading, spacing: HaloTokens.Layout.sectionGap) {
                            if !state.visibleStarters.isEmpty {
                                VStack(alignment: .leading, spacing: 0) {
                                    ForEach(state.visibleStarters, id: \.self) { question in
                                        AskStarterRow(question: question) { fillStarter(question) }
                                    }
                                }
                            }
                            recent
                            if let shortcut { AskLandingShortcutRow(shortcut: shortcut) }
                        }
                        .padding(.top, HaloTokens.Spacing.md)
                    }
                }
                .frame(maxWidth: HaloTokens.Layout.readingMeasure, alignment: .leading)
                .padding(.horizontal, HaloTokens.Layout.contentInset)
                .frame(maxWidth: .infinity)
                .padding(.top, AskLandingState.greetingTop(detailHeight: viewport.size.height))
                .padding(.bottom, HaloTokens.Layout.sectionGap)
            }
        }
        .background(HaloTokens.Color.ground.color, ignoresSafeAreaEdges: .all)
    }

    @ViewBuilder private var recent: some View {
        let chats = state.recent
        if !chats.isEmpty {
            VStack(alignment: .leading, spacing: HaloTokens.Spacing.xs) {
                Text("Recent")
                    .haloTextStyle(HaloTokens.Typography.headline)
                    .foregroundStyle(HaloTokens.Color.ink2.color)
                    .accessibilityAddTraits(.isHeader)
                ForEach(chats) { chat in
                    AskChatRow(chat: chat, format: format, now: now, open: openChat)
                }
                if let showAll {
                    Button("Show All", action: showAll)
                        .buttonStyle(HaloButtonStyle(.plain))
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                        .overlay {
                            AskPressControl(
                                label: "Show All", activate: showAll, washesHover: true, radius: HaloTokens.Radius.md)
                        }
                }
            }
        }
    }

    private func fading<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        let duration = AskLandingState.fadeDuration(appearance: appearance)
        return content()
            .animation(duration > 0 ? .easeOut(duration: duration) : nil) { view in
                view.opacity(leaving ? 0 : 1)
            }
            .allowsHitTesting(!leaving)
            .accessibilityHidden(leaving)
    }
}

private struct AskStarterRow: View {
    let question: String
    let activate: () -> Void
    @State private var hovered = false

    var body: some View {
        Text(question)
            .haloTextStyle(HaloTokens.Typography.body)
            .foregroundStyle(HaloTokens.Color.ink2.color)
            .padding(.horizontal, HaloTokens.Spacing.sm)
            .padding(.vertical, HaloTokens.Spacing.xs)
            .frame(maxWidth: .infinity, minHeight: HaloTokens.Layout.compactRow, alignment: .leading)
            .background {
                if hovered { RoundedRectangle(cornerRadius: HaloTokens.Radius.lg).fill(HaloTokens.Color.sunken.color) }
            }
            .accessibilityHidden(true)
            .overlay { AskPressControl(label: question, activate: activate) }
            .onHover { hovered = $0 }
    }
}

/// An AppKit focus target that leaves the SwiftUI ledger styling unchanged.
struct AskPressControl: NSViewRepresentable {
    let label: String
    var value: String? = nil
    var activateFrom: ((NSView) -> Void)? = nil
    var hint: String? = nil
    var activate: (() -> Void)? = nil
    var tooltip: String? = nil
    /// True where no SwiftUI label under the control fills on hover itself.
    var washesHover = false
    /// The wash's corner radius; nil is a capsule.
    var radius: CGFloat? = HaloTokens.Radius.lg
    /// Set when the control covers a whole Ask card: on a panel it draws no wash and passes the card its fill step.
    var cardStep: ((Double) -> Void)? = nil
    /// Set when the control covers a whole Ask card: its keyboard focus, for the card's focused edge.
    var cardFocus: ((Bool) -> Void)? = nil

    func makeNSView(context: Context) -> Control {
        let control = Control(title: "", target: nil, action: #selector(Control.press))
        control.target = control
        control.isBordered = false
        control.setAccessibilityElement(true)
        control.setAccessibilityRole(.button)
        return control
    }

    func updateNSView(_ control: Control, context: Context) {
        control.setAccessibilityLabel(label)
        control.setAccessibilityValue(value)
        control.setAccessibilityHelp(hint)
        control.toolTip = tooltip ?? hint
        control.washesHover = washesHover
        control.washRadius = radius
        control.cardStepChanged = cardStep
        control.cardFocusChanged = cardFocus
        control.washesTowardPanel = cardStep != nil && context.environment.askCardOnPanel
        control.activate = activate
        control.activateFrom = activateFrom
    }

    static func dismantleNSView(_ control: Control, coordinator: ()) {
        control.activate = nil
        control.activateFrom = nil
    }

    final class Control: AskWashButton {
        var activate: (() -> Void)?
        var activateFrom: ((NSView) -> Void)?
        override var acceptsFirstResponder: Bool { activateFrom != nil || super.acceptsFirstResponder }

        @objc func press() {
            if let activateFrom { activateFrom(self) } else { activate?() }
        }

        override func accessibilityPerformPress() -> Bool {
            guard isEnabled, activate != nil || activateFrom != nil else { return false }
            press()
            return true
        }

        override func keyDown(with event: NSEvent) {
            if event.charactersIgnoringModifiers == "\r", isEnabled { press() } else { super.keyDown(with: event) }
        }

        override func draw(_ dirtyRect: NSRect) {}
    }
}

/// Pass this only until the owner acknowledges the row. The host supplies the recorder and persists the choice.
public struct AskLandingShortcut {
    public let key: String?
    public let record: () -> Void
    public let done: (Bool) -> Void

    public init(key: String? = "⌃⌘K", record: @escaping () -> Void, done: @escaping (Bool) -> Void) {
        self.key = key
        self.record = record
        self.done = done
    }
}

private struct AskLandingShortcutRow: View {
    let shortcut: AskLandingShortcut
    @State private var enabled = true

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack {
                checkbox
                controls
            }
            VStack(alignment: .leading, spacing: HaloTokens.Spacing.sm) {
                checkbox
                controls
            }
        }
    }

    private var checkbox: some View {
        Toggle(shortcut.key.map { "Ask from any app with \($0)" } ?? "Ask from any app", isOn: $enabled)
            .toggleStyle(.checkbox)
    }

    private var controls: some View {
        HStack(spacing: HaloTokens.Spacing.sm) {
            Button("Record Shortcut…", action: shortcut.record)
                .buttonStyle(HaloButtonStyle(.plain))
            Button("Done") { shortcut.done(enabled) }
                .buttonStyle(HaloButtonStyle(.plain))
                .allowsHitTesting(false)
                .accessibilityHidden(true)
                .overlay {
                    AskPressControl(
                        label: "Done", activate: { shortcut.done(enabled) }, washesHover: true,
                        radius: HaloTokens.Radius.md)
                }
        }
    }
}
