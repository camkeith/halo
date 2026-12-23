import AppKit
import HaloCore
import HaloUI
import SwiftUI

/// A note in the main window (add-notes-editor D5, D7, D14, D18), pushed onto the library's stack through the owner
/// seam: the Archivo title field over the editor or the Reading view, the diff and As of views in their place, the
/// toolbar (Insert, Dictate, Source/Reading, the inspector toggle, More) and the inspector. The window title stays
/// "Notes", so a note title never reaches Saved Application State (D5).
struct NoteItemView: View {
    private let graphInspector: ((GraphTimeFilter?) -> AnyView?)?
    @State private var host: NoteEditorHost
    @FocusState private var titleFocused: Bool
    @FocusState private var pageFocused: Bool
    /// True until the page's first focus moves on, so the page is never a stop for Tab.
    @State private var takesFirstFocus = true

    init(host: NoteEditorHost, graphInspector: ((GraphTimeFilter?) -> AnyView?)? = nil) {
        self.graphInspector = graphInspector
        _host = State(initialValue: host)
    }

    var body: some View {
        content
            .navigationTitle(LibrarySection.notes.title)
            .navigationSubtitle(host.subtitle)
            .toolbar {
                ToolbarItemGroup(placement: .primaryAction) {
                    Button {
                        if host.insertPicker == nil { host.showInsert() } else { host.insertPicker = nil }
                    } label: {
                        Label(InsertPicker.title, systemImage: "plus")
                    }
                    .help(InsertPicker.help)
                    .disabled(!host.canInsert)
                    .popover(isPresented: insertShown, arrowEdge: .bottom) {
                        if let picker = host.insertPicker {
                            InsertPicker(
                                model: picker, insert: { item in Task { await host.insert(item) } },
                                chooseFile: { host.chooseAttachment() })
                        }
                    }
                    DictateToolbarItem(host: host, state: host.dictateState)
                        .frame(width: DictateItemView.side, height: DictateItemView.side)
                        .help(
                            host.dictateState == .unavailable
                                ? DictateItemView.unavailableHelp : DictateItemView.readyHelp)
                    Picker(NoteModePicker.label, selection: Binding(get: { host.mode }, set: { host.setMode($0) })) {
                        Text(NoteModePicker.source).tag(NoteEditorMode.source)
                        Text(NoteModePicker.reading).tag(NoteEditorMode.reading)
                    }
                    .pickerStyle(.segmented)
                    .help(NoteModePicker.help)
                    .disabled(host.diff != nil || host.asOf != nil)
                    Button {
                        host.inspectorShown.toggle()
                    } label: {
                        Label(NoteModePicker.inspector, systemImage: "sidebar.trailing")
                    }
                    .help(host.inspectorShown ? NoteModePicker.hideInspector : NoteModePicker.showInspector)
                    Menu {
                        Button(NoteExport.title, systemImage: "square.and.arrow.up") {
                            Task { await host.exportAndShow() }
                        }
                        Divider()
                        Button(NoteModePicker.saveVersion, systemImage: "bookmark") { host.savingVersion = true }
                        Button(NoteInspectorCopy.openAsOf, systemImage: "clock.arrow.circlepath") {
                            host.choosingAsOf = true
                        }
                        Divider()
                        Button(NoteInspectorCopy.moveToTrash, systemImage: "trash") {
                            NSApp.sendAction(
                                #selector(MainWindowController.moveNoteToTrash(_:)), to: nil, from: nil)
                        }
                    } label: {
                        Label(NoteModePicker.more, systemImage: "ellipsis").labelStyle(.iconOnly)
                    }
                    .labelStyle(.titleAndIcon)
                    .menuIndicator(.hidden)
                    .help(NoteModePicker.moreHelp)
                    .disabled(!host.canExport)
                }
            }
            .inspector(isPresented: $host.inspectorShown) {
                VStack(spacing: 0) {
                    NoteInspectorView(
                        tab: $host.inspectorTab, state: host.inspector, clock: host.clock,
                        actions: host.inspectorActions,
                        mentionsExpanded: host.mentionsExpanded
                    )
                    if host.isLoaded, host.diff == nil, host.asOf?.existed != false,
                        let panel = graphInspector?(host.asOf.map { .asOf($0.instant) })
                    {
                        Divider()
                        panel.frame(height: 225)
                    }
                }
                .inspectorColumnWidth(
                    min: HaloTokens.Layout.inspectorMin, ideal: HaloTokens.Layout.inspectorIdeal,
                    max: HaloTokens.Layout.inspectorMax)
            }
            .sheet(isPresented: $host.savingVersion) {
                SaveVersionSheet(
                    defaultName: host.defaultVersionName, save: { host.saveVersion(named: $0) },
                    cancel: { host.savingVersion = false })
            }
            .sheet(isPresented: $host.choosingAsOf) {
                AsOfChooserSheet(initial: host.clock.now, open: { instant in Task { await host.openAsOf(instant) } }) {
                    host.choosingAsOf = false
                }
            }
            .sheet(isPresented: $host.confirmingRemoveHistory) {
                RemoveHistoryConfirmation(
                    message: host.removeHistoryMessage, cancel: { host.confirmingRemoveHistory = false },
                    confirm: {
                        host.confirmingRemoveHistory = false
                        host.removeHistory()
                    })
            }
            .task { await host.load() }
            .onChange(of: host.canEdit, initial: true) { host.refreshEditingAccess() }
            .onDisappear { host.disappeared() }
            .onChange(of: host.focusTitleRequest) { titleFocused = true }
            .onChange(of: titleFocused) { _, focused in
                if !focused { host.commitTitle() }
            }
            // The page takes the window's first focus, not the title with its text selected, where a stray key would
            // replace it.
            .background {
                Color.clear
                    .focusable(takesFirstFocus)
                    .focusEffectDisabled()
                    .focused($pageFocused)
                    .accessibilityHidden(true)
            }
            .defaultFocus($pageFocused, true)
            .onChange(of: pageFocused) { _, focused in
                if !focused { takesFirstFocus = false }
            }
    }

    private var insertShown: Binding<Bool> {
        Binding(get: { host.insertPicker != nil }, set: { if !$0 { host.insertPicker = nil } })
    }

    /// The editor stays in the window under a diff or As of view: taking its scroll view out made the split view
    /// squeeze the inspector below its minimum width (snapshot review, task 16.2). Covered, it is hidden from
    /// VoiceOver, takes no clicks and gives up focus (`releaseEditorFocus`).
    private var content: some View {
        let covered = host.diff != nil || host.asOf != nil
        return NoteEditorView(editor: host.editor)
            .safeAreaInset(edge: .top, spacing: 0) { header }
            // The editor's scroll view starts below the title, and macOS 27.0 draws its own white band over a column
            // with no scroll view under the toolbar.
            .background { ColumnGround() }
            // The caption and history views cover the editor without changing the inspector split's sizing.
            .overlay(alignment: .bottom) { caption }
            .accessibilityHidden(covered)
            .allowsHitTesting(!covered)
            .overlay { historyContent }
            .onChange(of: covered) { _, isCovered in
                if isCovered { host.releaseEditorFocus() }
            }
    }

    @ViewBuilder private var historyContent: some View {
        if let diff = host.diff {
            DiffView(
                state: diff, clock: host.clock,
                restore: { if let id = host.inspector.history.selectedID { host.restore(versionID: id) } },
                done: { host.closeHistoryView() })
        } else if let asOf = host.asOf {
            if asOf.existed, let view = host.asOfEditor {
                NoteEditorView(editor: view)
                    .safeAreaInset(edge: .top, spacing: 0) {
                        AsOfBanner(
                            state: asOf, clock: host.clock,
                            restore: { if let id = host.asOfVersionID { host.restore(versionID: id) } },
                            done: { host.closeHistoryView() })
                    }
                    .background(HaloTokens.Color.ground.color, ignoresSafeAreaEdges: .all)
                    .onExitCommand { host.closeHistoryView() }
            } else {
                AsOfMissingView(state: asOf, clock: host.clock) { host.closeHistoryView() }
            }
        }
    }

    /// The title, leading-aligned with the text in the measure, and the taken-title line under it (D7).
    private var header: some View {
        VStack(alignment: .leading, spacing: HaloTokens.Spacing.xs) {
            NoteTitleField(title: $host.title, isEditable: host.isLoaded && host.canEdit) { host.commitTitle() }
                .focused($titleFocused)
            if host.isLoaded, !host.canEdit {
                Button("Verify Recovery Key to Edit") {
                    Task { _ = await host.coordinator.verifyRecovery() }
                }
                .buttonStyle(HaloButtonStyle(.secondary, size: .small))
            }
            if let taken = host.takenTitle {
                HStack(spacing: HaloTokens.Spacing.sm) {
                    Text(taken.message)
                        .haloTextStyle(HaloTokens.Typography.callout)
                        .foregroundStyle(HaloTokens.Color.ink2.color)
                    Button(NoteEditorHost.open) { host.openTaken() }
                        .buttonStyle(HaloButtonStyle(.secondary, size: .small))
                }
                .accessibilityElement(children: .contain)
            }
        }
        .padding(.horizontal, HaloTokens.Layout.contentInset)
        .padding(.top, HaloTokens.Layout.contentInset)
        // Text scrolled under the pinned title stops short of it.
        .padding(.bottom, HaloTokens.Spacing.sm)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(HaloTokens.Color.ground.color)
    }

    /// The attachment refusal caption under the editor (D12).
    @ViewBuilder private var caption: some View {
        if let message = host.context.paste.attachments.caption {
            AttachmentRefusalCaption(
                message: message,
                dismiss: { host.context.paste.attachments.dismissCaption() }
            )
            .padding(.horizontal, HaloTokens.Layout.contentInset)
            .padding(.vertical, HaloTokens.Spacing.md)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(HaloTokens.Color.ground.color)
        }
    }
}

/// The toolbar's Source/Reading control and inspector toggle copy.
enum NoteModePicker {
    static let label = "Mode"
    static let source = "Source"
    static let reading = "Reading"
    static let help = "Switch between source and the Reading view"
    static let inspector = "Inspector"
    static let showInspector = "Show Inspector"
    static let hideInspector = "Hide Inspector"
    static let saveVersion = "Save Version\u{2026}"
    static let more = "More"
    static let moreHelp = "Export, save a version, open an earlier one or move to Trash"
}

/// The note toolbar's Dictate item (D18), HaloUI's `DictateItemView` driven by the note view's state.
private struct DictateToolbarItem: NSViewRepresentable {
    let host: NoteEditorHost
    let state: DictateItemView.State

    func makeNSView(context: Context) -> DictateItemView {
        let view = DictateItemView()
        view.onPress = { [weak host] in host?.dictate() }
        view.level = { [weak host] in host?.context.dictation.level() ?? -160 }
        view.state = state
        return view
    }

    func updateNSView(_ view: DictateItemView, context: Context) {
        view.state = state
    }
}

/// Open As Of… (D14): a date and time, typed or picked, then Open.
private struct AsOfChooserSheet: View {
    @State private var instant: Date
    let open: @MainActor (Date) -> Void
    let cancel: @MainActor () -> Void

    init(initial: Date, open: @escaping @MainActor (Date) -> Void, cancel: @escaping @MainActor () -> Void) {
        _instant = State(initialValue: initial)
        self.open = open
        self.cancel = cancel
    }

    var body: some View {
        VStack(alignment: .leading, spacing: HaloTokens.Spacing.lg) {
            Text(NoteEditorHost.openAsOfTitle)
                .haloTextStyle(HaloTokens.Typography.titlePane)
                .foregroundStyle(HaloTokens.Color.ink.color)
                .accessibilityAddTraits(.isHeader)
            DatePicker(NoteEditorHost.openAsOfTitle, selection: $instant, in: ...Date.now)
                .datePickerStyle(.stepperField)
                .labelsHidden()
                .font(HaloFonts.font(HaloTokens.Typography.monoCode))
            DatePicker(NoteEditorHost.openAsOfTitle, selection: $instant, in: ...Date.now, displayedComponents: .date)
                .datePickerStyle(.graphical)
                .labelsHidden()
            HStack(spacing: HaloTokens.Spacing.sm) {
                Spacer()
                Button(NoteInspectorCopy.cancel) { cancel() }
                    .buttonStyle(HaloButtonStyle(.secondary))
                    .keyboardShortcut(.cancelAction)
                Button(NoteEditorHost.open) { open(instant) }
                    .buttonStyle(HaloButtonStyle(.primary))
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(HaloTokens.Spacing.xl)
        .frame(width: 320)
        .background(HaloTokens.Color.surface.color)
    }
}
