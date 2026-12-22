import SwiftUI

public enum AskRunInput: Equatable {
    case text(String)
    case anchor(Int)
}

public enum AskBlockInput: Equatable {
    case paragraph([AskRunInput])
    case bullet([AskRunInput])
    case numbered(Int, [AskRunInput])
    case code(String)
}

public struct AskSourceInput: Identifiable, Equatable {
    public var id: Int
    /// Stable identity of this cited passage, including the span when two passages come from one item.
    public let sourceID: String
    public var title: String
    public var symbol: String
    public var time: String
    public var excerpt: String
    public var label: String { "Source \(id), \(title), \(time)" }
    public init(id: Int, sourceID: String, title: String, symbol: String, time: String, excerpt: String = "") {
        self.id = id
        self.sourceID = sourceID
        self.title = title
        self.symbol = symbol
        self.time = time
        self.excerpt = excerpt
    }
}

public struct AskWebSourceInput: Equatable {
    public let title: String
    public let provider: String
    public let host: String?

    public init(title: String, provider: String, host: String?) {
        self.title = title
        self.provider = provider
        self.host = host
    }
}

public enum AskReplyResult: Equatable {
    case working, stopped, searchOnly
    /// Halo's own line, such as what it saved to Memory. Nothing generated it.
    case noModel
    case generated(model: String, mode: String)
    case failed(String, recovery: AskReplyRecovery? = nil)
    case interrupted(String, recovery: AskReplyRecovery? = nil)
    /// Forget cleared it (add-agent-memory D6).
    case forgotten

    public var notice: (message: String, recovery: AskReplyRecovery?)? {
        switch self {
        case .failed(let message, let recovery), .interrupted(let message, let recovery): (message, recovery)
        case .forgotten: ("This answer used something you asked Halo to forget.", nil)
        default: nil
        }
    }

    var isStopped: Bool {
        switch self {
        case .stopped, .interrupted: true
        default: false
        }
    }

    var provenance: String? {
        switch self {
        case .generated(let model, _): "on this Mac · \(model)"
        case .searchOnly: "on this Mac"
        default: nil
        }
    }
}

public enum AskReplyRecovery: Equatable {
    case retry, openModels, tryAgain, attachAsFile, cancelWait, saveReply
    case useSmaller(model: String)
    public var title: String {
        switch self {
        case .retry: "Retry"
        case .openModels: "Open Models"
        case .tryAgain: "Try Again"
        case .attachAsFile: "Attach as File"
        case .cancelWait: "Cancel"
        case .saveReply: "Save Reply"
        case .useSmaller(let model): "Use \(model) for This Reply"
        }
    }
}

public enum AskReplyAction: String, Sendable {
    case copy = "Copy"
    case retry = "Retry"
    case readAloud = "Read Aloud"
    case stopReading = "Stop Reading"
    case showWork = "Show Work"
    case more = "More"
    case markdown = "Copy as Markdown"
    case branch = "Branch into New Chat"
    case trash = "Move Chat to Trash"

    var symbol: String {
        switch self {
        case .copy: "doc.on.doc"
        case .retry: "arrow.clockwise"
        case .readAloud: "speaker.wave.2"
        case .stopReading: "stop"
        case .more: "ellipsis"
        case .showWork: "list.bullet"
        case .markdown: "doc.plaintext"
        case .branch: "arrow.triangle.branch"
        case .trash: "trash"
        }
    }
}

public struct AskReplyInput {
    public let versionID: String
    public var completed: [AskBlockInput]
    public var open: AskBlockInput?
    public var sources: [AskSourceInput]
    public var webSources: [AskWebSourceInput]
    public var result: AskReplyResult
    public var workLine: String
    public var evidence: [String]
    public var time: String
    public var timeTooltip: String
    public var spokenText: String
    public var spokenValue: String
    public var last: Bool
    public var readAloudAvailable: Bool
    public var reading: Bool
    public var retryAvailable: Bool
    public var copyAvailable: Bool
    public var branchAvailable: Bool
    public var canCancelWait: Bool
    public var ordinal: Int
    public var count: Int
    /// What this answer changed in the library, oldest first (add-agent-tools D14).
    public var changes: [AskChangeCard] = []
    /// A line beside Undo All, such as "Undid 3 of 4".
    public var changesNote: String?
    /// Cards that open with their Changes shown, by id; the snapshot fixtures use it.
    public var changesShown: Set<String> = []

    public init(
        versionID: String, completed: [AskBlockInput], open: AskBlockInput?, sources: [AskSourceInput],
        result: AskReplyResult,
        workLine: String, evidence: [String], time: String, timeTooltip: String, spokenText: String,
        spokenValue: String, last: Bool, readAloudAvailable: Bool, reading: Bool = false,
        ordinal: Int = 1, count: Int = 1, retryAvailable: Bool = true, copyAvailable: Bool = true,
        branchAvailable: Bool = false, canCancelWait: Bool = false, webSources: [AskWebSourceInput] = []
    ) {
        self.versionID = versionID
        self.completed = completed
        self.open = open
        self.sources = sources
        self.webSources = webSources
        self.result = result
        self.workLine = workLine
        self.evidence = evidence
        self.time = time
        self.timeTooltip = timeTooltip
        self.spokenText = spokenText
        self.spokenValue = spokenValue
        self.last = last
        self.readAloudAvailable = readAloudAvailable
        self.reading = reading
        self.ordinal = ordinal
        self.count = count
        self.retryAvailable = retryAvailable
        self.copyAvailable = copyAvailable
        self.branchAvailable = branchAvailable
        self.canCancelWait = canCancelWait
    }

    var actions: [AskReplyAction] {
        (copyAvailable ? [.copy] : []) + (retryAvailable ? [.retry] : [])
            + (readAloudAvailable ? [reading ? .stopReading : .readAloud] : []) + [.showWork, .more]
    }
    var moreItems: [AskReplyAction] {
        [.showWork] + (copyAvailable ? [.markdown] : []) + (branchAvailable ? [.branch] : []) + [.trash]
    }
    var timeLabel: String { result.isStopped ? "Stopped \(time)" : time }
    var visibleHallmark: String? { last ? result.provenance : nil }
}

public struct AskReplyView: View {
    private let version: VersionReplyView

    public init(
        reply: AskReplyInput, appearance: AskAppearance, recover: @escaping (AskReplyRecovery) -> Void,
        copy: @escaping () -> Bool = { false },
        presentMenu: ((NSMenu, NSView) -> Void)? = nil,
        perform: @escaping (AskReplyAction) -> Void,
        selectVersion: @escaping (Int) -> Void, citation: @escaping (Int, NSView) -> Void,
        openWebCitation: @escaping (Int) -> Void = { _ in },
        change: @escaping (AskChangeAction) -> Void = { _ in }
    ) {
        version = VersionReplyView(
            reply: reply, appearance: appearance, recover: recover, copy: copy, perform: perform,
            selectVersion: selectVersion, citation: citation, openWebCitation: openWebCitation,
            presentMenu: presentMenu, change: change)
    }

    public var body: some View { version.id(version.reply.versionID) }
}

private struct VersionReplyView: View {
    let reply: AskReplyInput
    let appearance: AskAppearance
    let recover: (AskReplyRecovery) -> Void
    let copy: () -> Bool
    let perform: (AskReplyAction) -> Void
    let selectVersion: (Int) -> Void
    let citation: (Int, NSView) -> Void
    let openWebCitation: (Int) -> Void
    let presentMenu: ((NSMenu, NSView) -> Void)?
    let change: (AskChangeAction) -> Void
    @State private var hover = false
    @State private var expanded = false
    @State private var copyFeedback = AskCopyFeedback()
    @State private var moreAnchor = AskMenuAnchor()
    @State private var focused = false
    @State private var keyboardFocus = false
    @Environment(\.colorScheme) private var scheme

    public init(
        reply: AskReplyInput, appearance: AskAppearance, recover: @escaping (AskReplyRecovery) -> Void,
        copy: @escaping () -> Bool,
        perform: @escaping (AskReplyAction) -> Void,
        selectVersion: @escaping (Int) -> Void, citation: @escaping (Int, NSView) -> Void,
        openWebCitation: @escaping (Int) -> Void, presentMenu: ((NSMenu, NSView) -> Void)?,
        change: @escaping (AskChangeAction) -> Void
    ) {
        self.change = change
        self.reply = reply
        self.appearance = appearance
        self.recover = recover
        self.copy = copy
        self.perform = perform
        self.selectVersion = selectVersion
        self.citation = citation
        self.openWebCitation = openWebCitation
        self.presentMenu = presentMenu
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            DisclosureGroup(reply.workLine, isExpanded: $expanded) {
                ForEach(reply.evidence.indices, id: \.self) { Text(reply.evidence[$0]) }
                    .haloTextStyle(HaloTokens.Typography.monoMeta)
            }
            .disclosureGroupStyle(
                HaloDisclosureStyle(ink: HaloTokens.Color.ink3, reduceMotion: appearance.reduceMotion)
            )
            .askRowFocus(fills: true).font(.system(size: 12)).foregroundStyle(HaloTokens.Color.ink3.color)
            if reply.canCancelWait {
                let title = AskReplyRecovery.cancelWait.title
                Text(title)
                    .padding(.horizontal, HaloTokens.Spacing.sm)
                    .frame(minHeight: 32)
                    .accessibilityHidden(true)
                    .overlay {
                        AskPressControl(
                            label: title, value: "", activate: { recover(.cancelWait) }, washesHover: true)
                    }
                    .askRowFocus()
            }
            VStack(alignment: .leading, spacing: 16) {
                ForEach(reply.completed.indices, id: \.self) { block(reply.completed[$0]) }
                if let open = reply.open { block(open) }
            }
            if let notice = reply.result.notice {
                Text(notice.message)
                if let recovery = notice.recovery {
                    Button(recovery.title) { recover(recovery) }
                        .askControlStyle(AskPlainButtonStyle(appearance: appearance))
                        .padding(.leading, -HaloTokens.Spacing.sm)
                        .askRowFocus()
                }
            }
            if !reply.changes.isEmpty {
                AskChangeList(
                    cards: reply.changes, note: reply.changesNote, shown: reply.changesShown, appearance: appearance,
                    perform: change)
            }
            if !reply.sources.isEmpty {
                citeCards
                if reply.result == .searchOnly {
                    ForEach(reply.sources, id: \.sourceID) { source in
                        if !source.excerpt.isEmpty {
                            Text("\(source.id). \(source.excerpt)")
                                .haloTextStyle(HaloTokens.Typography.body)
                        }
                    }
                }
            }
            if !reply.webSources.isEmpty {
                ForEach(reply.webSources.indices, id: \.self) { index in
                    webSource(reply.webSources[index], at: index)
                }
            }
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    AskRowActionStrip(
                        items: actionItems, revealed: reply.last || hover || focused || copyFeedback.deadline != nil,
                        appearance: appearance, copyAnswer: reply.copyAvailable ? { invoke(.copy) } : nil,
                        invoke: invokeNamed
                    )
                    .background(AskMenuAnchorView(anchor: moreAnchor))
                    AskVersions(
                        ordinal: reply.ordinal, count: reply.count, appearance: appearance, step: selectVersion)
                }
                HStack(spacing: 6) {
                    Text(reply.timeLabel).foregroundStyle(HaloTokens.Color.ink3.color).help(reply.timeTooltip)
                    if let provenance = reply.result.provenance {
                        HStack(spacing: 6) {
                            if case .generated = reply.result, let mark = HaloBrand.smallMark(dark: scheme == .dark) {
                                Image(nsImage: mark).resizable().frame(width: 14, height: 14)
                            }
                            if let text = reply.visibleHallmark {
                                Text(text)
                            } else if reply.result == .searchOnly {
                                Text(provenance)
                            }
                        }
                        .foregroundStyle(HaloTokens.Color.goldInk.color)
                        .help(provenance)
                        .accessibilityLabel(provenance)
                    }
                }
            }
            .haloTextStyle(HaloTokens.Typography.monoMeta)
        }
        .background {
            // Keyboard focus on the whole reply: a soft fill behind it, outside its layout, never a ring (D41).
            if keyboardFocus {
                RoundedRectangle(cornerRadius: HaloTokens.Radius.xl).fill(HaloTokens.Color.sunken.color)
                    .padding(-HaloTokens.Spacing.sm)
            }
        }
        .buttonStyle(.plain).focusable().focusEffectDisabled().askRowFocus { keyboardFocus = $0 }
        .onPreferenceChange(AskRowFocusKey.self) { focused = $0 }.onHover { hover = $0 }
        .accessibilityElement(children: .contain).accessibilityLabel(reply.spokenText).accessibilityValue(
            reply.spokenValue
        )
        .accessibilityActions { actions }
        .contextMenu { actions }
        .askCopyFeedback($copyFeedback)
    }

    /// Cards that fit side by side take their full width; the grid alone gave two of them four columns.
    private var citeCards: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: HaloTokens.Spacing.sm) {
                ForEach(reply.sources, id: \.sourceID) { citeCard($0).frame(width: AskCiteCard.width) }
            }
            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: 160, maximum: AskCiteCard.width))], alignment: .leading
            ) {
                ForEach(reply.sources, id: \.sourceID) { citeCard($0) }
            }
        }
    }

    private func citeCard(_ source: AskSourceInput) -> AskCiteCard {
        AskCiteCard(versionID: reply.versionID, source: source, appearance: appearance, activate: citation)
    }

    private func webSource(_ source: AskWebSourceInput, at index: Int) -> some View {
        AskWebSourceCard(source: source, index: index, appearance: appearance, open: { openWebCitation(index) })
    }

    private var actionItems: [AskRowActionStrip.Item] {
        var items = reply.actions.map { action in
            AskRowActionStrip.Item(
                name: action.rawValue,
                symbol: action == .showWork
                    ? nil : (action == .copy && copyFeedback.deadline != nil ? "checkmark" : action.symbol))
        }
        if let recovery = reply.result.notice?.recovery, !items.contains(where: { $0.name == recovery.title }) {
            items.append(.init(name: recovery.title, symbol: nil))
        }
        return items
    }

    private func invokeNamed(_ name: String) {
        if let recovery = reply.result.notice?.recovery, name == recovery.title {
            recover(recovery)
        } else if let action = AskReplyAction(rawValue: name) {
            invoke(action)
        }
    }

    private var actions: some View {
        ForEach(actionItems, id: \.name) { item in Button(item.name) { invokeNamed(item.name) } }
    }

    private func invoke(_ action: AskReplyAction) {
        switch action {
        case .more:
            guard let anchor = moreAnchor.view else { return }
            let menu = NSMenu()
            let items = reply.moreItems
            for item in items {
                menu.addItem(withTitle: item.rawValue, action: nil, keyEquivalent: "").isEnabled = true
            }
            let target = ReplyMenuTarget { index in invoke(items[index]) }
            for (index, item) in menu.items.enumerated() {
                item.tag = index
                item.target = target
                item.action = #selector(ReplyMenuTarget.choose(_:))
            }
            withExtendedLifetime(target) {
                if let presentMenu {
                    presentMenu(menu, anchor)
                } else {
                    _ = menu.popUp(positioning: nil, at: .zero, in: anchor)
                }
            }
        case .showWork:
            expanded = true
        case .copy, .markdown:
            if reply.copyAvailable && copy() { copyFeedback.confirm() }
        default: perform(action)
        }
    }

    @ViewBuilder private func block(_ block: AskBlockInput) -> some View {
        switch block {
        case .paragraph(let runs): prose(runs)
        case .bullet(let runs):
            HStack(alignment: .top) {
                Text("•")
                prose(runs)
            }
        case .numbered(let n, let runs):
            HStack(alignment: .top) {
                Text("\(n).")
                prose(runs)
            }
        case .code(let text): Text(text).haloTextStyle(HaloTokens.Typography.monoCode).textSelection(.enabled)
        }
    }

    private func prose(_ runs: [AskRunInput]) -> some View {
        var content = Text(verbatim: "")
        for run in runs {
            let segment: Text
            switch run {
            case .text(let text):
                let options = AttributedString.MarkdownParsingOptions(
                    interpretedSyntax: .inlineOnlyPreservingWhitespace)
                var markdown = (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
                markdown.link = nil
                segment = Text(markdown)
            case .anchor(let n):
                guard reply.sources.contains(where: { $0.id == n }) else { continue }
                segment = Text("\(n)").font(HaloFonts.font(HaloTokens.Typography.monoMeta))
                    .foregroundStyle(HaloTokens.Color.goldInk.color).baselineOffset(5)
                    .customAttribute(CitationNumber(number: n))
            }
            content = Text("\(content)\(segment)")
        }
        return content.font(.system(size: 15, design: .serif)).lineHeight(.exact(points: 24)).textSelection(.enabled)
            .overlayPreferenceValue(Text.LayoutKey.self) { layouts in
                GeometryReader { proxy in
                    if let layout = layouts.first {
                        let origin = proxy[layout.origin]
                        ForEach(placements(layout.layout, origin: origin)) { placement in
                            let source = placement.source
                            let rect = placement.rect
                            AskSourceControl(
                                versionID: reply.versionID, source: source, previewsOnHover: true, activate: citation
                            )
                            .frame(width: rect.width, height: rect.height)
                            .position(x: rect.midX, y: rect.midY).askRowFocus()
                        }
                    }
                }
            }
    }
    private struct Placement: Identifiable {
        struct ID: Hashable {
            let sourceID: String
            let occurrence: Int
        }
        let id: ID
        let source: AskSourceInput
        let rect: CGRect
    }

    private func placements(_ layout: Text.Layout, origin: CGPoint) -> [Placement] {
        var counts: [String: Int] = [:]
        return layout.flatMap { line in
            line.compactMap { run in
                guard let n = run[CitationNumber.self]?.number,
                    let source = reply.sources.first(where: { $0.id == n })
                else { return nil }
                let occurrence = counts[source.sourceID, default: 0]
                counts[source.sourceID] = occurrence + 1
                return Placement(
                    id: .init(sourceID: source.sourceID, occurrence: occurrence), source: source,
                    rect: run.typographicBounds.rect.offsetBy(dx: origin.x, dy: origin.y))
            }
        }
    }

}

@MainActor private final class ReplyMenuTarget: NSObject {
    let chooseIndex: (Int) -> Void
    init(_ chooseIndex: @escaping (Int) -> Void) { self.chooseIndex = chooseIndex }
    @objc func choose(_ sender: NSMenuItem) { chooseIndex(sender.tag) }
}

private struct CitationNumber: TextAttribute { let number: Int }

/// A native keyboard and VoiceOver target at the measured glyph (or card) location.
/// The owner receives this same view for positioning the citation popover and restoring focus.
private struct AskSourceControl: View {
    let versionID: String
    let source: AskSourceInput
    var previewsOnHover = false
    var radius = HaloTokens.Radius.sm
    /// Set when the control covers a source card (see `AskPressControl.cardStep` and `cardFocus`).
    var cardStep: ((Double) -> Void)? = nil
    var cardFocus: ((Bool) -> Void)? = nil
    let activate: (Int, NSView) -> Void
    @State private var focused = false

    var body: some View {
        NativeSourceControl(
            versionID: versionID, source: source, previewsOnHover: previewsOnHover, radius: radius,
            cardStep: cardStep, cardFocus: cardFocus, focusChanged: { focused = $0 }, activate: activate
        )
        .preference(key: AskRowFocusKey.self, value: focused)
    }
}

private struct NativeSourceControl: NSViewRepresentable {
    let versionID: String
    let source: AskSourceInput
    let previewsOnHover: Bool
    let radius: CGFloat
    let cardStep: ((Double) -> Void)?
    let cardFocus: ((Bool) -> Void)?
    let focusChanged: (Bool) -> Void
    let activate: (Int, NSView) -> Void

    func makeNSView(context: Context) -> AskSourceButton {
        let control = AskSourceButton()
        control.title = ""
        control.isBordered = false
        control.target = control
        control.action = #selector(AskSourceButton.pressed)
        return control
    }

    static func dismantleNSView(_ control: AskSourceButton, coordinator: ()) {
        control.invalidateAnchor()
    }

    func updateNSView(_ control: AskSourceButton, context: Context) {
        control.updateIdentity(version: versionID, source: source)
        control.previewsOnHover = previewsOnHover
        control.washRadius = radius
        control.cardStepChanged = cardStep
        control.cardFocusChanged = cardFocus
        control.washesTowardPanel = cardStep != nil && context.environment.askCardOnPanel
        control.focusChanged = focusChanged
        control.toolTip = source.excerpt.isEmpty ? source.label : "\(source.label)\n\(source.excerpt)"
        control.setAccessibilityLabel(source.label)
        control.open = { [weak control] in
            if let control { activate(source.id, control) }
        }
    }
}

@MainActor final class AskSourceButton: AskWashButton {
    var open: (() -> Void)?
    var focusChanged: ((Bool) -> Void)?
    private var voiceOverFocused = false
    private var versionID: String?
    private var source: AskSourceInput?
    weak var presenter: AskCitationPresenter?
    var previewsOnHover = false
    private var restoringFocus = false
    private var hoverTask: Task<Void, Never>?

    func updateIdentity(version: String, source: AskSourceInput) {
        if versionID != version || self.source != source {
            invalidateAnchor()
            versionID = version
            self.source = source
        }
    }

    func invalidateAnchor() {
        hoverTask?.cancel()
        open = nil
        presenter?.invalidate(self)
        presenter = nil
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil { invalidateAnchor() }
        super.viewWillMove(toWindow: newWindow)
    }

    override func accessibilityPerformPress() -> Bool {
        guard isEnabled, open != nil else { return false }
        pressed()
        return true
    }

    @objc func pressed() {
        hoverTask?.cancel()
        open?()
    }
    override func draw(_ dirtyRect: NSRect) {}

    func restoreAfterPreview() {
        restoringFocus = true
        window?.makeFirstResponder(self)
        restoringFocus = false
    }

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted { focusChanged?(true) }
        if accepted && previewsOnHover && !restoringFocus {
            Task { [weak self] in
                guard let self, window?.firstResponder === self else { return }
                pressed()
            }
        }
        return accepted
    }

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned { focusChanged?(voiceOverFocused) }
        return resigned
    }

    override func setAccessibilityFocused(_ value: Bool) {
        super.setAccessibilityFocused(value)
        voiceOverFocused = value
        focusChanged?(value || window?.firstResponder === self)
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        scheduleHover()
    }

    func scheduleHover() {
        guard previewsOnHover else { return }
        hoverTask?.cancel()
        hoverTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
            guard let self, window != nil else { return }
            pressed()
        }
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        hoverTask?.cancel()
    }
}

/// A cited item after a reply (`cite-card`): an `ask-card` with the source's symbol in a well, its number in gold-ink,
/// title and time. On a panel its control draws no wash and steps the card's fill instead (`AskWash.cardStep`).
struct AskCiteCard: View {
    static let width: CGFloat = 216

    let versionID: String
    let source: AskSourceInput
    let appearance: AskAppearance
    let activate: (Int, NSView) -> Void
    @Environment(\.askCardOnPanel) private var onPanel
    @State private var step = 0.0
    @State private var focused = false

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: source.symbol).frame(width: 48, height: 48)
                .background(AskCardBackground.well(onPanel: onPanel).color, in: RoundedRectangle(cornerRadius: 8))
            VStack(alignment: .leading) {
                HStack {
                    Text("\(source.id)").foregroundStyle(HaloTokens.Color.goldInk.color)
                    Text(source.title).font(.system(size: 13))
                }
                Text(source.time).haloTextStyle(HaloTokens.Typography.monoMeta)
                    .foregroundStyle(HaloTokens.Color.ink3.color)
            }
            Spacer(minLength: 0)
        }.padding(8).frame(maxWidth: Self.width).frame(height: 64)
            .askCardBackground(appearance, step: step, focused: focused)
            .accessibilityHidden(true)
            .overlay {
                AskSourceControl(
                    versionID: versionID, source: source, radius: HaloTokens.Radius.xl,
                    cardStep: { step = $0 }, cardFocus: { focused = $0 }, activate: activate
                )
                .askRowFocus()
            }
    }
}

/// A web result after a reply: the same card at radius 8, opening in the browser when it has a host.
struct AskWebSourceCard: View {
    let source: AskWebSourceInput
    let index: Int
    let appearance: AskAppearance
    let open: () -> Void
    @State private var step = 0.0
    @State private var focused = false

    var body: some View {
        let label = HStack(spacing: 8) {
            Text("Web \(index + 1)").foregroundStyle(HaloTokens.Color.goldInk.color)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: source.title)
                Text(verbatim: [source.provider, source.host].compactMap { $0 }.joined(separator: " · "))
                    .haloTextStyle(HaloTokens.Typography.monoMeta)
                    .foregroundStyle(HaloTokens.Color.ink3.color)
            }
            Spacer(minLength: 0)
            if source.host != nil { Image(systemName: "arrow.up.right") }
        }
        .padding(8)
        .frame(minHeight: 40)
        .askCardBackground(appearance, radius: 8, step: step, focused: focused)
        if source.host == nil {
            label.accessibilityElement(children: .combine)
        } else {
            label.accessibilityHidden(true)
                .overlay {
                    AskPressControl(
                        label: "Open \(source.title) in Browser", value: source.host ?? "",
                        activate: open, washesHover: true, cardStep: { step = $0 }, cardFocus: { focused = $0 }
                    )
                    .askRowFocus()
                }
        }
    }
}
