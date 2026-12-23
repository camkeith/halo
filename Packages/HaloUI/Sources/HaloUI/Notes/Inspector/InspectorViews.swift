import AppKit
import HaloNotes
import SwiftUI

/// What the inspector's controls ask the App to do. HaloUI never reads or writes the store.
public struct NoteInspectorActions {
    // Properties
    public var setType: @MainActor (_ nameKey: String, PropertyType) -> Void
    public var editInSource: @MainActor (_ name: String) -> Void
    // Links
    public var openNote: @MainActor (_ noteID: String) -> Void
    public var openTitle: @MainActor (_ title: String) -> Void
    public var create: @MainActor (_ title: String) -> Void
    public var link: @MainActor (MentionHit) -> Void
    public var linkAll: @MainActor ([MentionHit]) -> Void
    // Outline
    public var scrollTo: @MainActor (_ offset: Int) -> Void
    // History
    public var selectVersion: @MainActor (_ versionID: String) -> Void
    public var restore: @MainActor (_ versionID: String) -> Void
    public var openAsOf: @MainActor () -> Void
    public var removeFromHistory: @MainActor () -> Void

    public init(
        setType: @escaping @MainActor (String, PropertyType) -> Void = { _, _ in },
        editInSource: @escaping @MainActor (String) -> Void = { _ in },
        openNote: @escaping @MainActor (String) -> Void = { _ in },
        openTitle: @escaping @MainActor (String) -> Void = { _ in },
        create: @escaping @MainActor (String) -> Void = { _ in },
        link: @escaping @MainActor (MentionHit) -> Void = { _ in },
        linkAll: @escaping @MainActor ([MentionHit]) -> Void = { _ in },
        scrollTo: @escaping @MainActor (Int) -> Void = { _ in },
        selectVersion: @escaping @MainActor (String) -> Void = { _ in },
        restore: @escaping @MainActor (String) -> Void = { _ in },
        openAsOf: @escaping @MainActor () -> Void = {},
        removeFromHistory: @escaping @MainActor () -> Void = {}
    ) {
        self.setType = setType
        self.editInSource = editInSource
        self.openNote = openNote
        self.openTitle = openTitle
        self.create = create
        self.link = link
        self.linkAll = linkAll
        self.scrollTo = scrollTo
        self.selectVersion = selectVersion
        self.restore = restore
        self.openAsOf = openAsOf
        self.removeFromHistory = removeFromHistory
    }
}

/// Everything the inspector shows for one note.
public struct NoteInspectorState: Sendable, Equatable {
    public var properties: PropertiesPanelState
    public var links: LinksPanelState
    public var outline: OutlineState
    public var history: HistoryPanelState

    public init(
        properties: PropertiesPanelState, links: LinksPanelState, outline: OutlineState, history: HistoryPanelState
    ) {
        self.properties = properties
        self.links = links
        self.outline = outline
        self.history = history
    }
}

/// The note inspector (design D18): Properties, Links, Outline and History, switched by a
/// segmented control or ⌃⌥1 to ⌃⌥4. Opaque stone, no glass (design D20).
public struct NoteInspectorView: View {
    @Binding var tab: NoteInspectorTab
    let state: NoteInspectorState
    let clock: NoteClock
    let actions: NoteInspectorActions
    let mentionsExpanded: Bool

    public init(
        tab: Binding<NoteInspectorTab>, state: NoteInspectorState, clock: NoteClock = NoteClock(),
        actions: NoteInspectorActions, mentionsExpanded: Bool = false
    ) {
        _tab = tab
        self.state = state
        self.clock = clock
        self.actions = actions
        self.mentionsExpanded = mentionsExpanded
    }

    public static let tabPickerLabel = "Inspector"

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            InspectorTabControl(tab: $tab)
                .padding(.horizontal, HaloTokens.Spacing.lg)
                .padding(.vertical, HaloTokens.Spacing.md)
                .background {
                    // ⌃⌥1 to ⌃⌥4 switch tabs while the inspector holds focus.
                    ForEach(NoteInspectorTab.allCases) { item in
                        Button(item.title) { tab = item }
                            .keyboardShortcut(KeyEquivalent(item.shortcutDigit), modifiers: [.control, .option])
                            .hidden()
                    }
                }
            ScrollView {
                content
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, HaloTokens.Spacing.lg)
                    .padding(.bottom, HaloTokens.Spacing.xl)
            }
        }
        .frame(
            minWidth: HaloTokens.Layout.inspectorMin, idealWidth: HaloTokens.Layout.inspectorIdeal,
            maxWidth: HaloTokens.Layout.inspectorMax)
    }

    @ViewBuilder private var content: some View {
        switch tab {
        case .properties: PropertiesPanel(state: state.properties, actions: actions)
        case .links: LinksPanel(state: state.links, actions: actions, mentionsExpanded: mentionsExpanded)
        case .outline: OutlinePanel(state: state.outline, actions: actions)
        case .history: HistoryPanel(state: state.history, clock: clock, actions: actions)
        }
    }
}

/// The tabs, at the column's width. SwiftUI's segmented picker sometimes answers with the width its labels ask for (318
/// pt in a 288 pt column on macOS 27.0, once the tab had changed), which widened the inspector and pushed its margins
/// out of the column, so this is the same AppKit control with a size of its own.
private struct InspectorTabControl: NSViewRepresentable {
    @Binding var tab: NoteInspectorTab

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSSegmentedControl {
        let control = NSSegmentedControl(
            labels: NoteInspectorTab.allCases.map(\.title), trackingMode: .selectOne, target: context.coordinator,
            action: #selector(Coordinator.choose(_:)))
        control.segmentDistribution = .fillEqually
        control.setAccessibilityLabel(NoteInspectorView.tabPickerLabel)
        return control
    }

    func updateNSView(_ control: NSSegmentedControl, context: Context) {
        context.coordinator.select = { tab = NoteInspectorTab.allCases[$0] }
        control.selectedSegment = NoteInspectorTab.allCases.firstIndex(of: tab) ?? 0
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSSegmentedControl, context: Context) -> CGSize? {
        let ideal = nsView.intrinsicContentSize
        return CGSize(width: min(proposal.width ?? ideal.width, ideal.width), height: ideal.height)
    }

    final class Coordinator: NSObject {
        var select: ((Int) -> Void)?
        @objc func choose(_ control: NSSegmentedControl) { select?(control.selectedSegment) }
    }
}

// MARK: Shared pieces

/// An inspector section title: SF Pro 13 semibold in `ink2`.
struct InspectorSectionTitle: View {
    let text: String

    var body: some View {
        Text(text)
            .haloTextStyle(HaloTokens.Typography.headline)
            .foregroundStyle(HaloTokens.Color.ink2.color)
            .accessibilityAddTraits(.isHeader)
    }
}

/// The quiet line a tab shows when it has nothing.
struct InspectorEmptyLine: View {
    let text: String

    var body: some View {
        Text(text)
            .haloTextStyle(HaloTokens.Typography.body)
            .foregroundStyle(HaloTokens.Color.ink3.color)
            .padding(.top, HaloTokens.Spacing.sm)
    }
}

/// A line of another note with its marked ranges on the neutral `highlight` fill.
struct MarkedLineText: View {
    let line: LinkLine

    var body: some View {
        Text(attributed)
            .haloTextStyle(HaloTokens.Typography.body)
            .foregroundStyle(HaloTokens.Color.ink.color)
            .lineLimit(3)
            .accessibilityLabel(line.text)
    }

    var attributed: AttributedString {
        var text = AttributedString(line.text)
        let source = line.text as NSString
        for range in line.marked where NSMaxRange(range) <= source.length {
            guard let swiftRange = Range(range, in: line.text),
                let lower = AttributedString.Index(swiftRange.lowerBound, within: text),
                let upper = AttributedString.Index(swiftRange.upperBound, within: text)
            else { continue }
            text[lower..<upper].backgroundColor = HaloTokens.Color.highlight.color
        }
        return text
    }
}

// MARK: Properties (design D4)

public struct PropertiesPanel: View {
    let state: PropertiesPanelState
    let actions: NoteInspectorActions

    public init(state: PropertiesPanelState, actions: NoteInspectorActions) {
        self.state = state
        self.actions = actions
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: HaloTokens.Spacing.md) {
            if state.rows.isEmpty {
                InspectorEmptyLine(text: NoteInspectorCopy.noProperties)
            }
            ForEach(state.supported) { row in
                supportedRow(row)
            }
            ForEach(state.unsupported) { row in
                unsupportedRow(row)
            }
        }
    }

    private func supportedRow(_ row: PropertyRowState) -> some View {
        VStack(alignment: .leading, spacing: HaloTokens.Spacing.xs) {
            HStack(spacing: HaloTokens.Spacing.sm) {
                Text(row.name)
                    .haloTextStyle(HaloTokens.Typography.label)
                    .foregroundStyle(HaloTokens.Color.ink2.color)
                Spacer(minLength: HaloTokens.Spacing.sm)
                Menu {
                    ForEach(PropertyType.allCases, id: \.self) { type in
                        Button {
                            actions.setType(row.nameKey, type)
                        } label: {
                            if type == row.type {
                                Label(type.title, systemImage: "checkmark")
                            } else {
                                Text(type.title)
                            }
                        }
                    }
                } label: {
                    Text(row.type?.title ?? PropertyType.text.title)
                        .haloTextStyle(HaloTokens.Typography.caption)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .accessibilityLabel("\(NoteInspectorCopy.typeMenu) of \(row.name)")
            }
            Text(row.displayValue.isEmpty ? " " : row.displayValue)
                .haloTextStyle(HaloTokens.Typography.body)
                .foregroundStyle(HaloTokens.Color.ink.color)
                .textSelection(.enabled)
                .accessibilityLabel(row.name)
                .accessibilityValue(row.displayValue)
            if let mismatch = row.mismatch {
                Label(mismatch, systemImage: "exclamationmark.triangle")
                    .haloTextStyle(HaloTokens.Typography.callout)
                    .foregroundStyle(HaloTokens.Color.ink2.color)
            }
        }
    }

    private func unsupportedRow(_ row: PropertyRowState) -> some View {
        VStack(alignment: .leading, spacing: HaloTokens.Spacing.xs) {
            Text(row.name)
                .haloTextStyle(HaloTokens.Typography.label)
                .foregroundStyle(HaloTokens.Color.ink2.color)
            Text(row.displayValue.trimmingCharacters(in: .newlines))
                .haloTextStyle(HaloTokens.Typography.monoMeta)
                .foregroundStyle(HaloTokens.Color.ink2.color)
                .padding(HaloTokens.Spacing.sm)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    HaloTokens.Color.sunken.color,
                    in: RoundedRectangle(cornerRadius: HaloTokens.Radius.md, style: .continuous))
            Button(NoteInspectorCopy.editInSource) { actions.editInSource(row.name) }
                .buttonStyle(HaloButtonStyle(.secondary, size: .small))
        }
    }
}

// MARK: Links (design D10)

public struct LinksPanel: View {
    let state: LinksPanelState
    let actions: NoteInspectorActions
    @State private var mentionsExpanded: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(state: LinksPanelState, actions: NoteInspectorActions, mentionsExpanded: Bool = false) {
        self.state = state
        self.actions = actions
        _mentionsExpanded = State(initialValue: mentionsExpanded)
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: HaloTokens.Spacing.xl) {
            if state.isEmpty {
                InspectorEmptyLine(text: NoteInspectorCopy.noLinks)
            }
            if !state.backlinks.isEmpty {
                section(NoteInspectorCopy.backlinks) {
                    ForEach(state.backlinks) { group in
                        backlinkGroup(group)
                    }
                }
            }
            if !state.outgoing.isEmpty || !state.unresolved.isEmpty {
                section(NoteInspectorCopy.outgoing) {
                    ForEach(state.outgoing, id: \.self) { title in
                        Button(title) { actions.openTitle(title) }
                            .buttonStyle(.link)
                            .haloTextStyle(HaloTokens.Typography.body)
                            .foregroundStyle(HaloTokens.Color.ink.color)
                    }
                    if !state.unresolved.isEmpty {
                        Text(NoteInspectorCopy.notCreatedYet)
                            .haloTextStyle(HaloTokens.Typography.callout)
                            .foregroundStyle(HaloTokens.Color.ink3.color)
                            .padding(.top, HaloTokens.Spacing.xs)
                        ForEach(state.unresolved, id: \.self) { title in
                            HStack(spacing: HaloTokens.Spacing.sm) {
                                Text(title)
                                    .haloTextStyle(HaloTokens.Typography.body)
                                    .foregroundStyle(HaloTokens.Color.ink2.color)
                                    .lineLimit(1)
                                Spacer(minLength: HaloTokens.Spacing.sm)
                                Button(NoteInspectorCopy.create) { actions.create(title) }
                                    .buttonStyle(HaloButtonStyle(.secondary, size: .small))
                                    .accessibilityLabel("\(NoteInspectorCopy.create) \(title)")
                            }
                        }
                    }
                }
            }
            if !state.mentions.isEmpty {
                DisclosureGroup(isExpanded: $mentionsExpanded) {
                    VStack(alignment: .leading, spacing: HaloTokens.Spacing.md) {
                        ForEach(state.mentions) { hit in
                            mentionRow(hit)
                        }
                        Button(NoteInspectorCopy.linkAll) { actions.linkAll(state.mentions) }
                            .buttonStyle(HaloButtonStyle(.secondary, size: .small))
                    }
                    .padding(.top, HaloTokens.Spacing.sm)
                } label: {
                    InspectorSectionTitle(text: "\(NoteInspectorCopy.unlinkedMentions) (\(state.mentions.count))")
                }
                .disclosureGroupStyle(HaloDisclosureStyle(ink: HaloTokens.Color.ink2, reduceMotion: reduceMotion))
            }
            if !state.related.isEmpty {
                section(NoteInspectorCopy.related) {
                    ForEach(state.related) { note in
                        VStack(alignment: .leading, spacing: HaloTokens.Spacing.xxs) {
                            Button(note.title) { actions.openNote(note.id) }
                                .buttonStyle(.link)
                                .haloTextStyle(HaloTokens.Typography.label)
                                .foregroundStyle(HaloTokens.Color.ink.color)
                            Text(note.line)
                                .haloTextStyle(HaloTokens.Typography.callout)
                                .foregroundStyle(HaloTokens.Color.ink2.color)
                                .lineLimit(2)
                        }
                    }
                }
            }
        }
        .padding(.top, HaloTokens.Spacing.xs)
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: HaloTokens.Spacing.sm) {
            InspectorSectionTitle(text: title)
            content()
        }
    }

    private func backlinkGroup(_ group: BacklinkGroup) -> some View {
        VStack(alignment: .leading, spacing: HaloTokens.Spacing.xs) {
            Button(group.title) { actions.openNote(group.id) }
                .buttonStyle(.link)
                .haloTextStyle(HaloTokens.Typography.label)
                .foregroundStyle(HaloTokens.Color.ink.color)
            ForEach(group.occurrences) { occurrence in
                VStack(alignment: .leading, spacing: HaloTokens.Spacing.xxs) {
                    if let label = occurrence.label {
                        Text(label)
                            .haloTextStyle(HaloTokens.Typography.caption)
                            .foregroundStyle(HaloTokens.Color.ink3.color)
                    }
                    MarkedLineText(line: occurrence.line)
                }
                .padding(.leading, HaloTokens.Spacing.sm)
            }
        }
    }

    private func mentionRow(_ hit: MentionHit) -> some View {
        VStack(alignment: .leading, spacing: HaloTokens.Spacing.xxs) {
            HStack(spacing: HaloTokens.Spacing.sm) {
                Button(hit.noteTitle) { actions.openNote(hit.noteID) }
                    .buttonStyle(.link)
                    .haloTextStyle(HaloTokens.Typography.label)
                    .foregroundStyle(HaloTokens.Color.ink.color)
                Spacer(minLength: HaloTokens.Spacing.sm)
                Button(NoteInspectorCopy.link) { actions.link(hit) }
                    .buttonStyle(HaloButtonStyle(.secondary, size: .small))
                    .accessibilityLabel("\(NoteInspectorCopy.link) mention in \(hit.noteTitle)")
            }
            MarkedLineText(line: hit.line)
        }
    }
}

// MARK: Outline (design D11)

public struct OutlinePanel: View {
    let state: OutlineState
    let actions: NoteInspectorActions

    public init(state: OutlineState, actions: NoteInspectorActions) {
        self.state = state
        self.actions = actions
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: HaloTokens.Spacing.xxs) {
            if state.items.isEmpty {
                InspectorEmptyLine(text: NoteInspectorCopy.noHeadings)
            }
            ForEach(state.items) { item in
                let current = item.id == state.currentID
                Button {
                    actions.scrollTo(item.offset)
                } label: {
                    Text(item.text)
                        .haloTextStyle(item.level == 1 ? HaloTokens.Typography.label : HaloTokens.Typography.body)
                        .foregroundStyle(HaloTokens.Color.ink.color)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, minHeight: HaloTokens.Layout.compactRow - 8, alignment: .leading)
                        .padding(
                            .leading, CGFloat(max(0, item.level - 1)) * HaloTokens.Spacing.md + HaloTokens.Spacing.sm
                        )
                        .background(
                            RoundedRectangle(cornerRadius: HaloTokens.Radius.md, style: .continuous)
                                .fill(current ? HaloTokens.Color.selection.color : Color.clear)
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(item.text)
                .accessibilityValue("Heading level \(item.level)")
                .accessibilityAddTraits(current ? .isSelected : [])
            }
        }
    }
}

// MARK: History (design D14)

public struct HistoryPanel: View {
    let state: HistoryPanelState
    let clock: NoteClock
    let actions: NoteInspectorActions
    @State private var confirmingRemove = false

    public init(state: HistoryPanelState, clock: NoteClock, actions: NoteInspectorActions) {
        self.state = state
        self.clock = clock
        self.actions = actions
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: HaloTokens.Spacing.md) {
            HStack(spacing: HaloTokens.Spacing.sm) {
                Button(NoteInspectorCopy.openAsOf) { actions.openAsOf() }
                    .buttonStyle(HaloButtonStyle(.secondary, size: .small))
                Spacer(minLength: 0)
                Menu {
                    Button(NoteInspectorCopy.removeFromHistory, role: .destructive) { confirmingRemove = true }
                        .disabled(state.earlierCount == 0)
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .accessibilityLabel("More history actions")
            }
            if state.rows.count <= 1 {
                InspectorEmptyLine(text: NoteInspectorCopy.noVersions)
            }
            VStack(alignment: .leading, spacing: HaloTokens.Spacing.xxs) {
                ForEach(state.rows) { row in
                    historyRow(row)
                }
            }
            Text(NoteInspectorCopy.historyFooter)
                .haloTextStyle(HaloTokens.Typography.callout)
                .foregroundStyle(HaloTokens.Color.ink2.color)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, HaloTokens.Spacing.sm)
        }
        .sheet(isPresented: $confirmingRemove) {
            RemoveHistoryConfirmation(
                message: NoteInspectorCopy.removeConfirmation(count: state.earlierCount, title: state.noteTitle),
                cancel: { confirmingRemove = false },
                confirm: {
                    confirmingRemove = false
                    actions.removeFromHistory()
                })
        }
    }

    private func historyRow(_ row: HistoryRow) -> some View {
        let selected = row.id == state.selectedID
        return Button {
            actions.selectVersion(row.id)
        } label: {
            VStack(alignment: .leading, spacing: HaloTokens.Spacing.xxs) {
                if let name = row.name {
                    Text(name)
                        .haloTextStyle(HaloTokens.Typography.headline)
                        .foregroundStyle(HaloTokens.Color.ink.color)
                }
                HStack(spacing: HaloTokens.Spacing.sm) {
                    Text(clock.versionTime(row.createdAt))
                        .haloTextStyle(HaloTokens.Typography.monoMeta)
                        .foregroundStyle(HaloTokens.Color.ink2.color)
                    Text(row.author.label)
                        .haloTextStyle(HaloTokens.Typography.caption)
                        .foregroundStyle(HaloTokens.Color.ink2.color)
                }
                Text(row.message)
                    .haloTextStyle(HaloTokens.Typography.body)
                    .foregroundStyle(HaloTokens.Color.ink.color)
                    .lineLimit(2)
            }
            .padding(.vertical, HaloTokens.Spacing.xs)
            .padding(.horizontal, HaloTokens.Spacing.sm)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: HaloTokens.Radius.md, style: .continuous)
                    .fill(selected ? HaloTokens.Color.selection.color : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .contextMenu {
            Button(NoteInspectorCopy.restoreVersion) { actions.restore(row.id) }
        }
    }
}

/// Remove from History's confirmation (D14): Halo's destructive sheet, not a system alert, whose destructive label
/// is too faint in both appearances (lint guard 16, issues #119 and #177). The inspector and the note window use it.
public struct RemoveHistoryConfirmation: View {
    let message: String
    let cancel: @MainActor () -> Void
    let confirm: @MainActor () -> Void

    public init(
        message: String, cancel: @escaping @MainActor () -> Void, confirm: @escaping @MainActor () -> Void
    ) {
        self.message = message
        self.cancel = cancel
        self.confirm = confirm
    }

    public var body: some View {
        HaloDestructiveConfirmation(
            title: NoteInspectorCopy.removeFromHistoryTitle, message: message, confirmTitle: NoteInspectorCopy.remove,
            cancel: cancel, confirm: confirm)
    }
}
