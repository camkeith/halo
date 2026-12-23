import AppKit
import HaloCore
import SwiftUI

/// The Ask composer (composer spec R2.1, R2.7 to R2.9; add-ask D11): a 24 pt card with an optional notice line, the
/// card strip, the TextKit 2 field and one control row that never wraps. `+`, Look in, the model chip, the mic and
/// Send keep their frames through typing, cards, sending, streaming and stopping; only the documented size classes
/// by width change them.
public struct AskComposerView: View {
    @Binding var text: String
    @Binding private var origins: [AskInputSpan]
    @Binding private var webQuery: String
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
    @State private var webField = AskComposerFieldHandle()

    public init(
        text: Binding<String>,
        origins: Binding<[AskInputSpan]> = .constant([]),
        webQuery: Binding<String> = .constant(""),
        state: AskComposerState,
        actions: AskComposerActions,
        isLongPaste: @escaping (String) -> Bool,
        fieldHandle: AskComposerFieldHandle? = nil,
        micLevel: @escaping @MainActor () -> Double = { FloatingBarMotion.stoppedLevelDBFS },
        onControlFrames: (@MainActor ([AskComposerControl: CGRect]) -> Void)? = nil
    ) {
        _text = text
        _origins = origins
        _webQuery = webQuery
        self.state = state
        self.actions = actions
        self.isLongPaste = isLongPaste
        self.fieldHandle = fieldHandle
        self.micLevel = micLevel
        self.onControlFrames = onControlFrames
    }

    private var appearance: AskAppearance { state.appearance }
    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: HaloTokens.Radius.bubble, style: .continuous)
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
            if let web = state.web, web.expanded {
                webPanel(web)
            }
            AskComposerField(
                text: $text,
                origins: $origins,
                placeholder: state.placeholder,
                shortPlaceholder: state.shortPlaceholder,
                maxLines: state.maxLines,
                menuOpen: menuOpen,
                dictating: state.isLive,
                increaseContrast: appearance.increaseContrast,
                handle: fieldHandle,
                // The marks count UTF-16 units, which differ between two spellings of one accent.
                comparesUTF8Bytes: true,
                isLongPaste: isLongPaste,
                actions: fieldActions
            )
            .padding(.top, AskComposerMetrics.fieldInset)
            .padding(.horizontal, AskComposerMetrics.fieldInset)
            controlRow
                .padding(.top, AskComposerMetrics.fieldToRow)
                .padding([.horizontal, .bottom], AskComposerMetrics.inset)
        }
        // A window measures its minimum at width 0, where wrapping text (a notice, the web query under review) would be
        // one character wide and thousands of points tall.
        .frame(minWidth: AskComposerMetrics.minWidth)
        .animation(appearance.animation(0.16), value: state.cards.isEmpty)
        .animation(appearance.animation(HaloTokens.Motion.quick), value: state.notice)
        .background { shape.fill(HaloTokens.Color.selection.color) }
        .overlay { edge }
        .overlay { if state.isDropTarget { dropHint } }
        .clipShape(shape)
        .dropDestination(for: URL.self) { urls, _ in
            actions.dropFiles(urls)
        } isTargeted: { targeted in
            actions.dropTargeted(targeted)
        }
        .reportFrame(.card)
        // The controls mark keyboard focus with their soft fill (D41), never the system ring.
        .focusEffectDisabled()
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

    @ViewBuilder private var edge: some View {
        let edge: (token: ColorToken, width: CGFloat)? =
            state.isDropTarget ? (HaloTokens.Color.graphite, 2) : appearance.composerEdge(focused: focused)
        if let edge {
            shape.strokeBorder(edge.token.color, lineWidth: edge.width).allowsHitTesting(false)
        }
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
            VStack(alignment: .leading, spacing: 4) {
                Text(notice.text)
                    .haloTextStyle(HaloTokens.Typography.callout)
                    .foregroundStyle(HaloTokens.Color.ink.color)
                    .fixedSize(horizontal: false, vertical: true)
                if let box = notice.box { AskMemoryBox(box: box, tick: actions.tickNotice) }
            }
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
            HStack(spacing: gap) {
                attachButton
                lookInChip
                if let web = state.web { webButton(web) }
                modelChip(
                    compactIcon: state.web != nil && AskComposerSizeClass(composerWidth: composerWidth) == .narrow)
                historyHint(visible: AskComposerSizeClass.showsHistoryHint(composerWidth: composerWidth))
                HStack(spacing: AskComposerMetrics.micToSend) {
                    HStack(spacing: gap) {
                        if state.showsOpenInHalo { openInHaloButton }
                        micButton
                    }
                    sendButton
                }
            }
            .frame(width: proxy.size.width, height: AskComposerMetrics.control)
        }
        .frame(height: AskComposerMetrics.control)
    }

    /// Between controls, and around the model's name. Increase Contrast outlines each control, so it takes more air.
    private var gap: CGFloat {
        appearance.increaseContrast ? AskComposerMetrics.outlinedControlGap : AskComposerMetrics.controlGap
    }

    private var attachButton: some View {
        Button(action: actions.attach) {
            Image(systemName: "plus").font(.system(size: 16))
                .frame(width: AskComposerMetrics.control, height: AskComposerMetrics.control)
        }
        .askControlStyle(AskControlStyle(appearance: appearance))
        .help("Attach files (⇧⌘A)")
        .accessibilityLabel("Attach files")
        .reportFrame(.attach)
    }

    private var lookInChip: some View {
        let lookIn = state.lookIn
        return Button {
            openLookIn()
        } label: {
            Image(systemName: "line.3.horizontal.decrease")
                .font(.system(size: 16))
                .frame(width: AskComposerMetrics.control, height: AskComposerMetrics.control)
        }
        // The fill rests behind the glyph while Ask searches only part of the library, as Web's does while it is on.
        .askControlStyle(AskControlStyle(appearance: appearance, narrowed: lookIn.narrowed))
        .fixedSize()
        .background(AskMenuAnchorView(anchor: lookInAnchor))
        .help("Look in: \(lookIn.fullLabel)")
        .accessibilityLabel(lookIn.label)
        .accessibilityValue(lookIn.fullLabel)
        .accessibilityHint("Look in")
        .reportFrame(.lookIn)
    }

    private func webButton(_ web: AskComposerState.Web) -> some View {
        let title = web.needsSetup ? "Set up Web Search" : (web.enabled ? "Web" : "Web off")
        // The fill rests behind the globe while Web is on, so on and off differ by more than the glyph's tone.
        return Button(action: actions.toggleWebPanel) {
            Image(systemName: "globe").font(.system(size: 16))
                .frame(width: AskComposerMetrics.control, height: AskComposerMetrics.control)
        }
        .askControlStyle(AskControlStyle(appearance: appearance, narrowed: web.enabled || web.expanded))
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .overlay {
            AskPressControl(
                label: title, value: web.needsSetup ? "" : (web.enabled ? "On" : "Off"),
                activateFrom: { _ in actions.toggleWebPanel() }, tooltip: title, washesHover: true, radius: nil)
        }
        .reportFrame(.web)
    }

    private func webPanel(_ web: AskComposerState.Web) -> some View {
        VStack(alignment: .leading, spacing: HaloTokens.Spacing.sm) {
            HStack {
                webAction(web.enabled ? "Turn Web off" : "Turn Web on", action: actions.toggleWeb)
                    .padding(.leading, -HaloTokens.Spacing.sm)
                Spacer(minLength: 0)
                webAction("Close Web", action: actions.closeWebPanel)
                    .padding(.trailing, -HaloTokens.Spacing.sm)
            }
            if web.enabled {
                if web.offline {
                    Text("Web is unavailable while Offline is on.")
                        .haloTextStyle(HaloTokens.Typography.callout)
                } else if let review = web.review {
                    Text("Search with \(review.provider)")
                        .haloTextStyle(HaloTokens.Typography.callout)
                    Text(verbatim: review.endpoint.absoluteString)
                        .haloTextStyle(HaloTokens.Typography.body)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(verbatim: review.query)
                        .haloTextStyle(HaloTokens.Typography.body)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                    ViewThatFits(in: .horizontal) {
                        HStack { webReviewActions(canSubmit: web.canReview) }
                        VStack(alignment: .leading) { webReviewActions(canSubmit: web.canReview) }
                    }
                } else {
                    AskComposerField(
                        text: $webQuery,
                        placeholder: "Public search query", shortPlaceholder: "Public search query",
                        maxLines: 2, menuOpen: false, dictating: false,
                        increaseContrast: appearance.increaseContrast, handle: webField, comparesUTF8Bytes: true,
                        isLongPaste: { _ in false },
                        actions: AskComposerFieldActions(onReturn: actions.reviewWeb, onEscape: actions.closeWebPanel)
                    )
                    .accessibilityLabel("Public search query")
                    .task {
                        await Task.yield()
                        if !Task.isCancelled { webField.focus() }
                    }
                    if web.invalidQuery {
                        Text("Enter a shorter public query on one line.")
                            .haloTextStyle(HaloTokens.Typography.callout)
                    }
                    webAction("Review query", enabled: web.canReview && !webQuery.isEmpty, action: actions.reviewWeb)
                        .padding(.leading, -HaloTokens.Spacing.sm)
                }
            }
        }
        .foregroundStyle(HaloTokens.Color.ink.color)
        .padding(.horizontal, AskComposerMetrics.fieldInset)
        .padding(.vertical, HaloTokens.Spacing.sm)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(HaloTokens.Color.surface.color)
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder private func webReviewActions(canSubmit: Bool) -> some View {
        webAction("Edit query", action: actions.editWebQuery).padding(.leading, -HaloTokens.Spacing.sm)
        webAction("Search and Send", enabled: canSubmit, role: .primary, action: actions.submitWeb)
    }

    private func webAction(
        _ title: String, enabled: Bool = true, role: HaloButtonStyle.Role = .plain,
        action: @escaping @MainActor () -> Void
    ) -> some View {
        Button(title, action: action)
            .buttonStyle(HaloButtonStyle(role, size: .small))
            .disabled(!enabled)
            .allowsHitTesting(false)
            .accessibilityHidden(enabled)
            .overlay {
                if enabled {
                    AskPressControl(
                        label: title, activateFrom: { _ in action() }, washesHover: true,
                        radius: HaloTokens.Radius.md)
                }
            }
    }

    private func modelChip(compactIcon: Bool) -> some View {
        let model = state.model
        return Button {
            openModelMenu()
        } label: {
            if compactIcon {
                Image(systemName: "cpu")
                    .frame(width: AskComposerMetrics.control, height: AskComposerMetrics.control)
            } else {
                Text(model.label).haloTextStyle(HaloTokens.Typography.body).lineLimit(1)
                    .padding(.horizontal, appearance.increaseContrast ? HaloTokens.Spacing.md : gap)
                    .frame(height: AskComposerMetrics.control)
            }
        }
        .askControlStyle(AskControlStyle(appearance: appearance))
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
        .askControlStyle(AskControlStyle(appearance: appearance))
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
        .askControlStyle(AskControlStyle(appearance: appearance, live: state.isLive))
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
        .askControlStyle(AskSendStyle(appearance: appearance, enabled: state.sendEnabled))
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
                .buttonStyle(HaloButtonStyle(.primary, size: .small))
                .fixedSize()
        }
        .padding(12)
    }
}

/// The composer's controls, for frame reports.
public enum AskComposerControl: String, Sendable, Hashable, CaseIterable {
    case card, attach, lookIn, model, openInHalo, mic, send, web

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
