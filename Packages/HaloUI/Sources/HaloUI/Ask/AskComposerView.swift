import AppKit
import SwiftUI

/// The Ask composer (composer spec R2.1, R2.7 to R2.9; add-ask D11): a 24 pt card with an optional notice line, the
/// card strip, the TextKit 2 field and one control row that never wraps. `+`, Look in, the model chip, the mic and
/// Send keep their frames through typing, cards, sending, streaming and stopping; only the documented size classes
/// by width change them.
public struct AskComposerView: View {
    @Binding var text: String
    let state: AskComposerState
    let actions: AskComposerActions
    let isLongPaste: (String) -> Bool
    let fieldHandle: AskComposerFieldHandle?
    /// The microphone's level in dBFS while dictating into the field, read by the live hourglass each frame.
    let micLevel: @MainActor () -> Double
    /// Reports each control's frame in the card's coordinates after layout, for the layout stability checks
    /// (add-ask D11) without an accessibility client.
    let onControlFrames: (@MainActor ([AskComposerControl: CGRect]) -> Void)?

    @State private var focused = false
    @State private var menuOpen = false
    @State private var lookInAnchor = AskMenuAnchor()
    @State private var modelAnchor = AskMenuAnchor()

    public init(
        text: Binding<String>,
        state: AskComposerState,
        actions: AskComposerActions,
        isLongPaste: @escaping (String) -> Bool,
        fieldHandle: AskComposerFieldHandle? = nil,
        micLevel: @escaping @MainActor () -> Double = { FloatingBarMotion.stoppedLevelDBFS },
        onControlFrames: (@MainActor ([AskComposerControl: CGRect]) -> Void)? = nil
    ) {
        _text = text
        self.state = state
        self.actions = actions
        self.isLongPaste = isLongPaste
        self.fieldHandle = fieldHandle
        self.micLevel = micLevel
        self.onControlFrames = onControlFrames
    }

    private var appearance: AskAppearance { state.appearance }
    private var shape: RoundedRectangle {
        let radius = state.host == .quickAsk ? HaloTokens.Radius.bubble : HaloTokens.Radius.composer
        return RoundedRectangle(cornerRadius: radius, style: .continuous)
    }

    public var body: some View {
        VStack(spacing: 0) {
            if let notice = state.notice {
                noticeLine(notice)
                    .transition(.opacity)
            }
            AskCardStrip(cards: state.cards, removable: true, appearance: appearance, actions: actions.card)
                .frame(height: AskCardStrip.height(for: state.cards))
                .clipped()
            AskComposerField(
                text: $text,
                placeholder: state.placeholder,
                shortPlaceholder: state.shortPlaceholder,
                maxLines: state.maxLines,
                menuOpen: menuOpen,
                dictating: state.isLive,
                increaseContrast: appearance.increaseContrast,
                handle: fieldHandle,
                isLongPaste: isLongPaste,
                actions: fieldActions
            )
            .padding(.top, AskComposerMetrics.fieldInset)
            .padding(.horizontal, AskComposerMetrics.fieldInset)
            controlRow
                .padding(.top, AskComposerMetrics.fieldToRow)
                .padding([.horizontal, .bottom], AskComposerMetrics.inset)
        }
        .animation(appearance.animation(0.16), value: state.cards.isEmpty)
        .animation(appearance.animation(HaloTokens.Motion.quick), value: state.notice)
        .background { shell }
        .overlay { edge }
        .overlay { if state.isDropTarget { dropHint } }
        .clipShape(shape)
        .modifier(ComposerShadow(enabled: state.host == .main))
        .dropDestination(for: URL.self) { urls, _ in
            actions.dropFiles(urls)
        } isTargeted: { targeted in
            actions.dropTargeted(targeted)
        }
        .reportFrame(.card)
        .coordinateSpace(.named(AskComposerControl.space))
        .onPreferenceChange(AskControlFramesKey.self) { frames in
            MainActor.assumeIsolated { onControlFrames?(frames) }
        }
    }

    private var fieldActions: AskComposerFieldActions {
        AskComposerFieldActions(
            onReturn: actions.returnPressed,
            onCommandReturn: actions.sendNow,
            onEscape: actions.escape,
            onHistory: actions.history,
            onLongPaste: actions.longPaste,
            onBackspaceAtStart: actions.backspaceAtStart,
            onFocusChange: { isFocused in
                focused = isFocused
                actions.focusChanged(isFocused)
            },
            onFileDropTargeted: actions.dropTargeted,
            onFileDrop: actions.dropFiles
        )
    }

    // MARK: Card

    @ViewBuilder private var shell: some View {
        if state.host == .quickAsk {
            shape.fill(HaloTokens.Color.selection.color)
        } else {
            switch appearance.composerFill {
            case .solid:
                shape.fill(HaloTokens.Color.surface.color)
            case .glass(let tint):
                Color.clear.glassEffect(.regular.tint(HaloTokens.Color.surface.color.opacity(tint)), in: shape)
            }
        }
    }

    private var edge: some View {
        let edge: (token: ColorToken, width: CGFloat) =
            if state.isDropTarget {
                (HaloTokens.Color.graphite, 2)
            } else if state.host == .quickAsk && !focused {
                (HaloTokens.Color.rule, 0)
            } else {
                appearance.composerEdge(focused: focused)
            }
        return shape.strokeBorder(edge.token.color, lineWidth: edge.width)
            .allowsHitTesting(false)
    }

    /// State 25: the 2 pt graphite edge and "Drop to attach".
    private var dropHint: some View {
        ZStack {
            shape.fill(HaloTokens.Color.surface.color.opacity(0.92))
            shape.strokeBorder(HaloTokens.Color.graphite.color, lineWidth: 2)
            Text("Drop to attach")
                .haloTextStyle(HaloTokens.Typography.callout)
                .foregroundStyle(HaloTokens.Color.ink2.color)
        }
        .allowsHitTesting(false)
    }

    private func noticeLine(_ notice: AskComposerState.Notice) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: notice.symbol)
                .font(.system(size: 13))
                .foregroundStyle(notice.token.color)
                .accessibilityHidden(true)
            Text(notice.text)
                .haloTextStyle(HaloTokens.Typography.callout)
                .foregroundStyle(HaloTokens.Color.ink.color)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let title = notice.actionTitle {
                AskInlineButton(title: title, action: actions.noticeAction).fixedSize()
            }
        }
        .padding(.top, 12)
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
        .accessibilityElement(children: .contain)
    }

    // MARK: Control row

    private var controlRow: some View {
        GeometryReader { proxy in
            let composerWidth = proxy.size.width + 2 * AskComposerMetrics.inset
            let sizeClass = AskComposerSizeClass(composerWidth: composerWidth)
            HStack(spacing: AskComposerMetrics.controlGap) {
                attachButton
                lookInChip(sizeClass)
                modelChip(sizeClass)
                historyHint(visible: AskComposerSizeClass.showsHistoryHint(composerWidth: composerWidth))
                HStack(spacing: AskComposerMetrics.micToSend) {
                    HStack(spacing: AskComposerMetrics.controlGap) {
                        if state.showsOpenInHalo { openInHaloButton }
                        micButton
                    }
                    sendButton
                }
            }
            .frame(width: proxy.size.width, height: AskComposerMetrics.control)
            // Size classes switch by width during a resize with no implicit animation.
            .animation(nil, value: sizeClass)
        }
        .frame(height: AskComposerMetrics.control)
    }

    private var attachButton: some View {
        Button(action: actions.attach) {
            Image(systemName: "plus").font(.system(size: 16))
                .frame(width: AskComposerMetrics.control, height: AskComposerMetrics.control)
        }
        .buttonStyle(AskControlStyle(appearance: appearance))
        .help("Attach files (⇧⌘A)")
        .accessibilityLabel("Attach files")
        .reportFrame(.attach)
    }

    @ViewBuilder private func lookInChip(_ sizeClass: AskComposerSizeClass) -> some View {
        let lookIn = state.lookIn
        Button {
            openLookIn()
        } label: {
            if state.host == .quickAsk {
                Image(systemName: "globe").font(.system(size: 16))
                    .frame(width: AskComposerMetrics.control, height: AskComposerMetrics.control)
            } else {
                HStack(spacing: 4) {
                    if sizeClass == .narrow {
                        Image(systemName: lookIn.symbol).font(.system(size: 16))
                    } else {
                        Text(lookIn.label).haloTextStyle(HaloTokens.Typography.body).fixedSize()
                        Spacer(minLength: 0)
                    }
                    Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
                }
                .padding(.leading, sizeClass == .narrow ? 8 : 12)
                .padding(.trailing, sizeClass == .narrow ? 4 : 8)
                .frame(minWidth: sizeClass == .narrow ? AskComposerMetrics.control : AskComposerMetrics.lookInMinWidth)
                .frame(height: AskComposerMetrics.control)
            }
        }
        .buttonStyle(AskControlStyle(appearance: appearance, narrowed: state.host != .quickAsk && lookIn.narrowed))
        .fixedSize()
        .background(AskMenuAnchorView(anchor: lookInAnchor))
        .help("Look in: \(lookIn.fullLabel)")
        .accessibilityLabel(lookIn.label)
        .accessibilityValue(lookIn.fullLabel)
        .accessibilityHint("Look in")
        .reportFrame(.lookIn)
    }

    @ViewBuilder private func modelChip(_ sizeClass: AskComposerSizeClass) -> some View {
        let model = state.model
        Button {
            openModelMenu()
        } label: {
            HStack(spacing: 4) {
                switch sizeClass {
                case .narrow where state.host != .quickAsk:
                    Image(systemName: "gauge.with.dots.needle.50percent").font(.system(size: 16))
                case .compact where state.host != .quickAsk:
                    Text(model.family).haloTextStyle(HaloTokens.Typography.body).fixedSize()
                case .regular, .compact, .narrow:
                    Text(model.label).haloTextStyle(HaloTokens.Typography.body).lineLimit(1)
                }
                if state.host != .quickAsk {
                    Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
                }
            }
            .padding(.leading, state.host == .quickAsk ? 4 : (sizeClass == .narrow ? 8 : 12))
            .padding(.trailing, state.host == .quickAsk ? 4 : (sizeClass == .narrow ? 4 : 8))
            .frame(height: AskComposerMetrics.control)
        }
        .buttonStyle(AskControlStyle(appearance: appearance))
        .fixedSize()
        .background(AskMenuAnchorView(anchor: modelAnchor))
        .help(model.tooltip)
        .accessibilityLabel(model.spokenLabel)
        .accessibilityHint("Model")
        .reportFrame(.model)
    }

    /// The gap between the chips and the trailing controls; it holds the history hint while walking history.
    private func historyHint(visible: Bool) -> some View {
        ViewThatFits(in: .horizontal) {
            if visible, let hint = state.historyHint {
                Text(hint)
                    .haloTextStyle(HaloTokens.Typography.monoMeta)
                    .foregroundStyle(HaloTokens.Color.ink3.color)
                    .lineLimit(1)
                    .fixedSize()
                    .padding(.horizontal, 8)
                    .help(state.historyHintTooltip ?? hint)
                    .accessibilityHidden(true)
            }
            Color.clear.frame(width: 0)
        }
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .trailing)
    }

    private var openInHaloButton: some View {
        Button(action: actions.openInHalo) {
            Image(systemName: "arrow.up.forward.app").font(.system(size: 16))
                .frame(width: AskComposerMetrics.control, height: AskComposerMetrics.control)
        }
        .buttonStyle(AskControlStyle(appearance: appearance))
        .help("Open in Halo (⌘J)")
        .accessibilityLabel("Open in Halo")
        .reportFrame(.openInHalo)
    }

    /// The mic and the live capsule are one element whose label changes (composer spec 12.1). The capsule grows
    /// leftward into the gap, anchored to Send.
    private var micButton: some View {
        Button(action: actions.mic) {
            micContent
        }
        .buttonStyle(AskControlStyle(appearance: appearance, live: state.isLive))
        .fixedSize()
        .animation(
            appearance.reduceMotion ? nil : .spring(duration: HaloTokens.Motion.turn, bounce: 0), value: state.isLive
        )
        .help(state.isLive ? "Return or click finishes. Escape cancels." : state.micTooltip)
        .accessibilityLabel(state.isLive ? "Stop dictating" : "Dictate")
        .accessibilityValue(liveValue)
        .reportFrame(.mic)
        .popover(isPresented: micPopoverShown, arrowEdge: .top) {
            if let popover = state.micPopover {
                AskMicPopoverView(popover: popover, action: actions.micPopoverAction)
            }
        }
    }

    @ViewBuilder private var micContent: some View {
        switch state.mic {
        case .idle:
            Image(systemName: "mic").font(.system(size: 16))
                .frame(width: AskComposerMetrics.control, height: AskComposerMetrics.control)
        case .live(let model, let timer, _):
            let size = AskLiveCapsule.size(withTimer: timer != nil)
            HStack(spacing: AskLiveCapsule.timerGap) {
                HourglassMark(model: model, level: micLevel)
                    .frame(width: AskLiveCapsule.glyph, height: AskLiveCapsule.glyph)
                if let timer {
                    Text(timer)
                        .haloTextStyle(HaloTokens.Typography.monoTimer)
                        .foregroundStyle(
                            (appearance.increaseContrast ? HaloTokens.Color.ink : HaloTokens.Color.ink2).color
                        )
                        .fixedSize()
                }
            }
            .frame(width: size.width, height: size.height)
        }
    }

    private var liveValue: String {
        if case .live(_, _, let value) = state.mic { return value }
        return ""
    }

    private var micPopoverShown: Binding<Bool> {
        Binding(get: { state.micPopover != nil }, set: { shown in if !shown { actions.dismissMicPopover() } })
    }

    /// Send and Stop are one element: only the glyph cross-fades and the label changes (composer spec 5.6).
    private var sendButton: some View {
        Button {
            if state.sendSlot == .stop { actions.stop() } else { actions.send() }
        } label: {
            ZStack {
                Image(systemName: "arrow.up").font(.system(size: 14, weight: .semibold))
                    .opacity(state.sendSlot == .stop ? 0 : 1)
                Image(systemName: "stop.fill").font(.system(size: 11))
                    .opacity(state.sendSlot == .stop ? 1 : 0)
            }
            .frame(width: AskComposerMetrics.control, height: AskComposerMetrics.control)
        }
        .buttonStyle(AskSendStyle(appearance: appearance, enabled: state.sendEnabled))
        .disabled(!state.sendEnabled)
        .animation(appearance.animation(HaloTokens.Motion.quick), value: state.sendSlot)
        .animation(appearance.animation(HaloTokens.Motion.quick), value: state.sendEnabled)
        .help(state.sendTooltip)
        .accessibilityLabel(state.sendLabel)
        .reportFrame(.send)
    }

    // MARK: Menus

    private func openLookIn() {
        guard let view = lookInAnchor.view else { return }
        let menu = LookInMenu(input: state.lookIn.menu, onToggle: actions.toggleLookIn)
        menuOpen = true
        menu.popUp(below: view)
        menuOpen = false
    }

    private func openModelMenu() {
        guard let view = modelAnchor.view else { return }
        let menu = AskModelMenu(model: state.model, choose: actions.chooseModel, getModel: actions.getModel)
        menuOpen = true
        menu.popUp(below: view)
        menuOpen = false
    }
}

/// The microphone's one-line popover (state 27): the sentence and its one action.
struct AskMicPopoverView: View {
    let popover: AskComposerState.MicPopover
    let action: @MainActor () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Text(popover.text)
                .haloTextStyle(HaloTokens.Typography.callout)
                .foregroundStyle(HaloTokens.Color.ink.color)
                .fixedSize()
            Button(popover.actionTitle, action: action)
                .buttonStyle(HaloButtonStyle(.secondary, size: .small))
                .fixedSize()
        }
        .padding(12)
    }
}

/// The composer's shadow (`elevation.composer`: 0 1 2 at 6 percent and 0 8 32 at 8 percent black). Quick Ask uses
/// the panel's window shadow instead.
private struct ComposerShadow: ViewModifier {
    let enabled: Bool

    func body(content: Content) -> some View {
        if enabled {
            content
                .shadow(color: .black.opacity(0.06), radius: 1, y: 1)
                .shadow(color: .black.opacity(0.08), radius: 16, y: 8)
        } else {
            content
        }
    }
}

/// The composer's controls, for frame reports.
public enum AskComposerControl: String, Sendable, Hashable, CaseIterable {
    case card, attach, lookIn, model, openInHalo, mic, send

    static let space = "ask.composer"
}

struct AskControlFramesKey: PreferenceKey {
    static let defaultValue: [AskComposerControl: CGRect] = [:]

    static func reduce(value: inout [AskComposerControl: CGRect], nextValue: () -> [AskComposerControl: CGRect]) {
        value.merge(nextValue()) { _, new in new }
    }
}

extension View {
    fileprivate func reportFrame(_ control: AskComposerControl) -> some View {
        background {
            GeometryReader { proxy in
                Color.clear.preference(
                    key: AskControlFramesKey.self, value: [control: proxy.frame(in: .named(AskComposerControl.space))])
            }
        }
    }
}
