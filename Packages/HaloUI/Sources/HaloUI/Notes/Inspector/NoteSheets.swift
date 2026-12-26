import SwiftUI

/// File › Save Version… (design D14): one field, Save and Cancel.
public struct SaveVersionSheet: View {
    @State private var name: String
    let save: @MainActor (String) -> Void
    let cancel: @MainActor () -> Void

    public init(
        defaultName: String, save: @escaping @MainActor (String) -> Void, cancel: @escaping @MainActor () -> Void
    ) {
        _name = State(initialValue: defaultName)
        self.save = save
        self.cancel = cancel
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: HaloTokens.Spacing.lg) {
            Text(NoteInspectorCopy.saveVersionTitle)
                .haloTextStyle(HaloTokens.Typography.titlePane)
                .foregroundStyle(HaloTokens.Color.ink.color)
                .accessibilityAddTraits(.isHeader)
            TextField(NoteInspectorCopy.versionName, text: $name)
                .textFieldStyle(.roundedBorder)
                .accessibilityLabel(NoteInspectorCopy.versionName)
            HStack(spacing: HaloTokens.Spacing.sm) {
                Spacer()
                Button(NoteInspectorCopy.cancel) { cancel() }
                    .buttonStyle(HaloButtonStyle(.secondary))
                    .keyboardShortcut(.cancelAction)
                Button(NoteInspectorCopy.save) { save(trimmed) }
                    .buttonStyle(HaloButtonStyle(.primary))
                    .keyboardShortcut(.defaultAction)
                    .disabled(trimmed.isEmpty)
            }
        }
        .padding(HaloTokens.Spacing.xl)
        .frame(width: 360)
        .background(HaloTokens.Color.surface.color)
    }

    private var trimmed: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
}

/// A template in the Templates sheet.
public struct TemplateRow: Sendable, Equatable, Identifiable {
    public var id: String
    public var title: String

    public init(id: String, title: String) {
        self.id = id
        self.title = title
    }
}

/// What the Templates sheet is for (design D16).
public enum TemplatesSheetMode: Sendable, Equatable {
    /// File › Templates: New Template, Edit and Move to Trash.
    case manage
    /// Insert Template…: choose one to insert at the caret.
    case insert
    /// New Note from Template…: choose one to start a note.
    case newNote

    public var title: String {
        switch self {
        case .manage: NoteInspectorCopy.templates
        case .insert: NoteInspectorCopy.insertTemplate
        case .newNote: NoteInspectorCopy.newNoteFromTemplate
        }
    }

    /// The choosing button; nil when managing.
    public var chooseTitle: String? {
        switch self {
        case .manage: nil
        case .insert: NoteInspectorCopy.insert
        case .newNote: NoteInspectorCopy.createNote
        }
    }
}

public struct TemplatesSheetActions {
    public var choose: @MainActor (_ templateID: String) -> Void
    public var newTemplate: @MainActor () -> Void
    public var edit: @MainActor (_ templateID: String) -> Void
    public var moveToTrash: @MainActor (_ templateID: String) -> Void
    public var close: @MainActor () -> Void

    public init(
        choose: @escaping @MainActor (String) -> Void = { _ in },
        newTemplate: @escaping @MainActor () -> Void = {},
        edit: @escaping @MainActor (String) -> Void = { _ in },
        moveToTrash: @escaping @MainActor (String) -> Void = { _ in },
        close: @escaping @MainActor () -> Void = {}
    ) {
        self.choose = choose
        self.newTemplate = newTemplate
        self.edit = edit
        self.moveToTrash = moveToTrash
        self.close = close
    }
}

/// File › Templates and the two template choosers (design D16).
public struct TemplatesSheet: View {
    let mode: TemplatesSheetMode
    let templates: [TemplateRow]
    let loading: Bool
    let actions: TemplatesSheetActions
    @State private var selection: String?

    public init(
        mode: TemplatesSheetMode, templates: [TemplateRow], selection: String? = nil, loading: Bool = false,
        actions: TemplatesSheetActions
    ) {
        self.mode = mode
        self.templates = templates
        self.loading = loading
        self.actions = actions
        _selection = State(initialValue: selection ?? templates.first?.id)
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: HaloTokens.Spacing.lg) {
            Text(mode.title)
                .haloTextStyle(HaloTokens.Typography.titlePane)
                .foregroundStyle(HaloTokens.Color.ink.color)
                .accessibilityAddTraits(.isHeader)
            if loading {
                ProgressView("Loading templates…")
                    .frame(maxWidth: .infinity, minHeight: 160)
            } else if templates.isEmpty {
                VStack(alignment: .leading, spacing: HaloTokens.Spacing.xs) {
                    Text(NoteInspectorCopy.noTemplates)
                        .haloTextStyle(HaloTokens.Typography.label)
                        .foregroundStyle(HaloTokens.Color.ink.color)
                    Text(NoteInspectorCopy.templatesLine)
                        .haloTextStyle(HaloTokens.Typography.callout)
                        .foregroundStyle(HaloTokens.Color.ink2.color)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, minHeight: 160, alignment: .topLeading)
            } else {
                List(templates, selection: $selection) { template in
                    Text(template.title)
                        .haloTextStyle(HaloTokens.Typography.body)
                        .foregroundStyle(HaloTokens.Color.ink.color)
                        .tag(template.id)
                }
                .listStyle(.bordered)
                .frame(minHeight: 160)
                .accessibilityLabel(NoteInspectorCopy.templates)
            }
            HStack(spacing: HaloTokens.Spacing.sm) {
                if mode == .manage {
                    Button(NoteInspectorCopy.newTemplate) { actions.newTemplate() }
                        .buttonStyle(HaloButtonStyle(.secondary))
                    Button(NoteInspectorCopy.edit) { selection.map(actions.edit) }
                        .buttonStyle(HaloButtonStyle(.secondary))
                        .disabled(selection == nil)
                    Button(NoteInspectorCopy.moveToTrash) { selection.map(actions.moveToTrash) }
                        .buttonStyle(HaloButtonStyle(.secondary))
                        .disabled(selection == nil)
                }
                Spacer()
                if let chooseTitle = mode.chooseTitle {
                    Button(NoteInspectorCopy.cancel) { actions.close() }
                        .buttonStyle(HaloButtonStyle(.secondary))
                        .keyboardShortcut(.cancelAction)
                    Button(chooseTitle) { selection.map(actions.choose) }
                        .buttonStyle(HaloButtonStyle(.primary))
                        .keyboardShortcut(.defaultAction)
                        .disabled(selection == nil)
                } else {
                    Button(NoteInspectorCopy.done) { actions.close() }
                        .buttonStyle(HaloButtonStyle(.primary))
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(HaloTokens.Spacing.xl)
        .frame(width: 440)
        .background(HaloTokens.Color.surface.color)
        .onExitCommand { actions.close() }
        .onChange(of: templates.map(\.id)) { _, ids in
            if !ids.contains(where: { $0 == selection }) { selection = ids.first }
        }
    }
}

/// The caption under the editor when a pasted or dropped file was not added (design D12):
/// SF Pro 12/15 in `ink2`, no fill, no icon, a close button. The App dismisses it on the
/// next edit.
public struct AttachmentRefusalCaption: View {
    let message: String
    let dismiss: @MainActor () -> Void

    public init(refusal: AttachmentRefusal, dismiss: @escaping @MainActor () -> Void) {
        self.init(message: refusal.message, dismiss: dismiss)
    }

    public init(message: String, dismiss: @escaping @MainActor () -> Void) {
        self.message = message
        self.dismiss = dismiss
    }

    public var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: HaloTokens.Spacing.sm) {
            Text(message)
                .haloTextStyle(HaloTokens.Typography.callout)
                .foregroundStyle(HaloTokens.Color.ink2.color)
                .fixedSize(horizontal: false, vertical: true)
            Button(action: dismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(HaloTokens.Color.ink3.color)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(NoteInspectorCopy.dismiss)
        }
        .frame(maxWidth: HaloTokens.Layout.readingMeasure, alignment: .leading)
        .accessibilityElement(children: .contain)
    }
}
