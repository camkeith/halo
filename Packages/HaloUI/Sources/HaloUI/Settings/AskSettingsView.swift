import SwiftUI

/// Settings › Ask (add-ask D15): the model for replies, when Quick Ask starts a new chat, the Quick Ask shortcut, how
/// long chats are kept with the space they use, Delete All Chats…, and web search (add-ask-web-search). The host maps
/// its models into these inputs; this view holds only its own dialogs' state.
public struct AskSettingsView: View {
    public struct ModelChoice: Identifiable, Equatable {
        public let id: String?
        public let title: String
        public let isAvailable: Bool

        public init(id: String?, title: String, isAvailable: Bool = true) {
            self.id = id
            self.title = title
            self.isAvailable = isAvailable
        }
    }

    public enum IdleTimeout: Int, CaseIterable, Sendable {
        case never = 0
        case fiveMinutes = 5
        case fifteenMinutes = 15
        case sixtyMinutes = 60

        public var title: String { self == .never ? "Never" : "\(rawValue) minutes" }
    }

    /// Keep chats: Forever (the default), 1 year, 90 days or 30 days. The raw value is the window in days, 0 Forever.
    public enum KeepChats: Int, CaseIterable, Sendable {
        case forever = 0
        case oneYear = 365
        case ninetyDays = 90
        case thirtyDays = 30

        public var title: String {
            switch self {
            case .forever: "Forever"
            case .oneYear: "1 year"
            case .ninetyDays: "90 days"
            case .thirtyDays: "30 days"
            }
        }

        public var days: Int? { self == .forever ? nil : rawValue }
    }

    /// A shorter Keep chats that would delete chats now, waiting for its answer.
    public struct RetentionQuestion: Equatable {
        public let choice: KeepChats
        public let count: Int

        public init(choice: KeepChats, count: Int) {
            self.choice = choice
            self.count = count
        }

        public var title: String {
            "Delete \(count) \(count == 1 ? "chat" : "chats") older than \(choice.title)?"
        }
    }

    public enum Strings {
        public static let getModel = "Get Model…"
        public static let deleteAll = "Delete All Chats…"
        public static let deleteAllTitle = "Delete All Chats?"
        public static let deleteAllMessage =
            "Chats move to Trash, where you can put them back for 30 days. Erase Immediately deletes them and their attachments now, without Undo."
        public static let moveToTrash = "Move to Trash"
        public static let eraseNow = "Erase Immediately"
        public static let retentionMessage = "These chats and their attachments are deleted now, without Trash."
        public static let modelFooter =
            "Ask answers on this Mac. Your questions and chats stay on it, except a web search you approve."
        public static let usesMemory = "Use memory"
        public static let changesLibrary = "Let Ask change your library"
        public static let changesFooter =
            "Each change is shown under the answer with Undo. Ask never deletes anything for good."
        public static let memoryFooter =
            "Ask saves what you tell it to remember, and reads Memory when it answers. Memory stays on this Mac. When this is off, Memory keeps what it has."
    }

    private let modelChoices: [ModelChoice]
    @Binding private var model: String?
    @Binding private var idleTimeout: IdleTimeout
    @Binding private var keepChats: KeepChats
    private let retentionQuestion: RetentionQuestion?
    private let storage: String?
    private let shortcut: AnyView?
    private let webSearchSection: AnyView?
    private let getModel: @MainActor () -> Void
    private let answerRetention: @MainActor (Bool) -> Void
    private let deleteAll: (@MainActor (_ erase: Bool) -> Void)?
    private let usesMemory: Binding<Bool>?
    private let memories: DeletionExtra?
    private let changesLibrary: Binding<Bool>?
    @State private var confirmDeleteAll: Bool

    /// `usesMemory` is nil while Memory is not offered, `changesLibrary` while no tool is (add-agent-tools D14).
    public init(
        modelChoices: [ModelChoice], model: Binding<String?>, idleTimeout: Binding<IdleTimeout>,
        keepChats: Binding<KeepChats> = .constant(.forever), retentionQuestion: RetentionQuestion? = nil,
        storage: String?, shortcut: AnyView? = nil, webSearchSection: AnyView? = nil,
        getModel: @escaping @MainActor () -> Void, answerRetention: @escaping @MainActor (Bool) -> Void = { _ in },
        deleteAll: (@MainActor (_ erase: Bool) -> Void)? = nil, confirmsDeleteAll: Bool = false,
        usesMemory: Binding<Bool>? = nil, memories: DeletionExtra? = nil, changesLibrary: Binding<Bool>? = nil
    ) {
        self.modelChoices = modelChoices
        _model = model
        _idleTimeout = idleTimeout
        _keepChats = keepChats
        self.retentionQuestion = retentionQuestion
        self.storage = storage
        self.shortcut = shortcut
        self.webSearchSection = webSearchSection
        self.getModel = getModel
        self.answerRetention = answerRetention
        self.deleteAll = deleteAll
        self.usesMemory = usesMemory
        self.memories = memories
        self.changesLibrary = changesLibrary
        _confirmDeleteAll = State(initialValue: confirmsDeleteAll)
    }

    /// True when no choice names a model that can answer now, so the pane offers Get Model….
    public var offersGetModel: Bool { !modelChoices.contains { $0.id != nil && $0.isAvailable } }

    public var body: some View {
        SettingsPane {
            Section {
                if modelChoices.isEmpty {
                    LabeledContent("Model") {
                        Button(Strings.getModel, action: getModel)
                    }
                } else {
                    Picker("Model", selection: $model) {
                        ForEach(modelChoices) { choice in
                            Text(choice.title)
                                .tag(choice.id)
                                .disabled(!choice.isAvailable)
                        }
                    }
                    if offersGetModel {
                        LabeledContent("") { Button(Strings.getModel, action: getModel) }
                    }
                }
                Picker("Start a new chat after", selection: $idleTimeout) {
                    ForEach(IdleTimeout.allCases, id: \.self) { timeout in
                        Text(timeout.title).tag(timeout)
                    }
                }
            } footer: {
                Text(Strings.modelFooter)
            }
            if let usesMemory {
                Section {
                    Toggle(Strings.usesMemory, isOn: usesMemory)
                } footer: {
                    Text(Strings.memoryFooter)
                }
            }
            if let changesLibrary {
                Section {
                    Toggle(Strings.changesLibrary, isOn: changesLibrary)
                } footer: {
                    Text(Strings.changesFooter)
                }
            }
            if let shortcut { Section { shortcut } }
            Section {
                Picker("Keep chats", selection: $keepChats) {
                    ForEach(KeepChats.allCases, id: \.self) { choice in
                        Text(choice.title).tag(choice)
                    }
                }
                if let storage { LabeledContent("Storage", value: storage) }
                if let deleteAll {
                    LabeledContent("") {
                        Button(Strings.deleteAll) { confirmDeleteAll = true }
                    }
                    .sheet(isPresented: $confirmDeleteAll) {
                        HaloDestructiveConfirmation(
                            title: Strings.deleteAllTitle, message: Strings.deleteAllMessage,
                            confirmTitle: Strings.eraseNow, cancel: { confirmDeleteAll = false },
                            confirm: {
                                confirmDeleteAll = false
                                deleteAll(true)
                            },
                            alternative: (
                                Strings.moveToTrash,
                                {
                                    confirmDeleteAll = false
                                    deleteAll(false)
                                }
                            ), extra: memories)
                    }
                }
            }
            webSearchSection
        }
        .sheet(
            isPresented: Binding(get: { retentionQuestion != nil }, set: { if !$0 { answerRetention(false) } })
        ) {
            if let retentionQuestion {
                // The host clears the question when it takes the answer, so the dismissal after it changes nothing.
                HaloDestructiveConfirmation(
                    title: retentionQuestion.title, message: Strings.retentionMessage, confirmTitle: "Delete",
                    cancel: { answerRetention(false) }, confirm: { answerRetention(true) })
            }
        }
    }
}
