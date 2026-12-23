import AppKit
import HaloCore
import HaloUI
import Observation
import SwiftUI
import UniformTypeIdentifiers

/// One Add… or Sign In… from its first field to its end. Nothing is contacted before Connect, and the browser opens
/// only after Sign In (add-agent-tools D11, D12).
@MainActor @Observable final class AddConnectedTool: Identifiable {
    enum Phase: Equatable {
        case form
        case connecting
        /// The server wants a sign-in. The owner sees where before the browser opens.
        case signIn(MCPSignIn.Plan)
        case inBrowser(MCPSignIn.Plan)
        case done
    }

    /// One variable of a program, with an identity that stays when another one is removed.
    struct Field: Identifiable {
        let id = UUID()
        var variable = MCPSecret.Variable(name: "", value: "", isSecret: true)
    }

    var draft = ConnectedTools.Draft()
    /// Arguments as the owner types them, one on each line.
    var argumentLines = ""
    var fields: [Field] = []
    var clientID = ""
    private(set) var phase: Phase
    private(set) var problem: String?
    let offersPrograms: Bool
    /// The server that signs in again, instead of a new one.
    private let existing: String?
    @ObservationIgnored private let tools: ConnectedTools?
    @ObservationIgnored private var work: Task<Void, Never>?

    init(tools: ConnectedTools, existing: String? = nil) {
        self.tools = tools
        self.existing = existing
        phase = existing == nil ? .form : .connecting
        offersPrograms = ConnectedToolsOffer.programs(
            macOS: ProcessInfo.processInfo.operatingSystemVersion.majorVersion)
    }

    /// For the fixtures: one phase, which goes nowhere.
    init(phase: Phase, draft: ConnectedTools.Draft = .init(), problem: String? = nil, offersPrograms: Bool = false) {
        tools = nil
        existing = nil
        self.phase = phase
        self.draft = draft
        self.problem = problem
        self.offersPrograms = offersPrograms
        argumentLines = draft.arguments.joined(separator: "\n")
        fields = draft.variables.map { Field(variable: $0) }
    }

    var isBusy: Bool {
        switch phase {
        case .connecting, .inBrowser: true
        case .form, .signIn, .done: false
        }
    }

    func connect() {
        guard phase == .form, let tools else { return }
        draft.arguments = argumentLines.split(separator: "\n").map(String.init)
        draft.variables = fields.map(\.variable)
        if let wrong = draft.problem {
            problem = wrong
            return
        }
        run(.connecting) { await self.take(await tools.add(self.draft)) }
    }

    func planSignIn() {
        guard let tools, let existing else { return }
        run(.connecting) { await self.take(await tools.planSignIn(existing)) }
    }

    func signIn() {
        guard case .signIn(let plan) = phase, let tools else { return }
        let id = clientID.trimmingCharacters(in: .whitespacesAndNewlines)
        if plan.needsClientID, id.isEmpty {
            problem = MCPSignInFlow.Refusal.needsClientID.sentence
            return
        }
        run(.inBrowser(plan)) {
            do throws(ConnectedTools.SignInError) {
                let session = try await tools.signIn(plan, clientID: id.isEmpty ? nil : id)
                if let existing = self.existing {
                    self.problem = await tools.finishSignIn(existing, session: session)
                    self.phase = self.problem == nil ? .done : .signIn(plan)
                } else {
                    await self.take(await tools.add(self.draft, session: session))
                }
            } catch {
                self.problem = error.sentence
                self.phase = .signIn(plan)
            }
            // The browser is in front now.
            NSApp.activate()
        }
    }

    private func take(_ outcome: ConnectedTools.AddOutcome) async {
        switch outcome {
        case .added: phase = .done
        case .needsSignIn(let plan): phase = .signIn(plan)
        case .failed(let sentence):
            problem = sentence
            phase = .form
        }
    }

    private func run(_ phase: Phase, _ body: @escaping () async -> Void) {
        problem = nil
        self.phase = phase
        work = Task { await body() }
    }

    /// Cancel, or the sheet closed: the connection and the local address of a sign-in end with it.
    func stop() {
        work?.cancel()
        draft.token = ""
        draft.variables = []
        fields = []
    }
}

struct ConnectedToolsAddSheet: View {
    @Bindable var model: AddConnectedTool
    let close: () -> Void

    enum Strings {
        static let program =
            "This program runs on your Mac and can use the internet. It does not get Halo’s permissions."
        static let address = "Halo contacts this address when you press Connect."
        static let signIn = "This server needs you to sign in in your browser."
        static let keeps = "Halo keeps the sign-in in your keychain and sends it only to this server."
        /// GitHub and Asana, for example, take only apps that were registered with them.
        static let clientID =
            "This server does not register apps by itself. Enter the client ID of an app you registered with it, or cancel and add the server with a personal token."
        static let waiting = "Finish in your browser. Halo waits up to five minutes."
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Form { content }.formStyle(.grouped).scrollContentBackground(.hidden)
            HStack(spacing: HaloTokens.Spacing.sm) {
                if model.isBusy { ProgressView().controlSize(.small) }
                if let problem = model.problem {
                    Text(problem).font(.footnote).fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                Button("Cancel", role: .cancel, action: close).keyboardShortcut(.cancelAction)
                button
            }
            .padding(HaloTokens.Spacing.xl)
        }
        .frame(width: 480)
        .background(HaloTokens.Color.ground.color)
        .onChange(of: model.phase) { if model.phase == .done { close() } }
    }

    @ViewBuilder private var button: some View {
        switch model.phase {
        case .form, .connecting, .done:
            Button("Connect", action: model.connect).keyboardShortcut(.defaultAction).disabled(model.isBusy)
        case .signIn, .inBrowser:
            Button("Sign In…", action: model.signIn).keyboardShortcut(.defaultAction).disabled(model.isBusy)
        }
    }

    @ViewBuilder private var content: some View {
        switch model.phase {
        case .form, .connecting, .done: form.disabled(model.isBusy)
        case .signIn(let plan): signIn(plan, isWaiting: false)
        case .inBrowser(let plan): signIn(plan, isWaiting: true)
        }
    }

    @ViewBuilder private var form: some View {
        Section {
            TextField("Name", text: $model.draft.name, prompt: Text("Linear"))
            if model.offersPrograms {
                Picker("Kind", selection: $model.draft.kind) {
                    Text("Address").tag(MCPServerKind.http)
                    Text("Program").tag(MCPServerKind.program)
                }
                .pickerStyle(.segmented)
            }
            switch model.draft.kind {
            case .http:
                TextField("Address", text: $model.draft.address, prompt: Text("https://mcp.example.org/mcp"))
                SecureField("Token", text: $model.draft.token, prompt: Text("Optional"))
            case .program: program
            }
        } header: {
            Text("Add a connected tool")
        } footer: {
            Text(model.draft.kind == .program ? Strings.program : Strings.address)
        }
    }

    @ViewBuilder private var program: some View {
        LabeledContent("Program") {
            HStack(spacing: HaloTokens.Spacing.sm) {
                Text(verbatim: model.draft.address.isEmpty ? "None" : model.draft.address)
                    .lineLimit(1).truncationMode(.middle)
                Button("Choose…", action: choose)
            }
        }
        TextField(
            "Arguments", text: $model.argumentLines, prompt: Text("One on each line"), axis: .vertical
        ).lineLimit(1...6)
        ForEach($model.fields) { $field in
            HStack(spacing: HaloTokens.Spacing.sm) {
                TextField("Variable", text: $field.variable.name, prompt: Text("NAME")).labelsHidden()
                if field.variable.isSecret {
                    SecureField("Value", text: $field.variable.value).labelsHidden()
                } else {
                    TextField("Value", text: $field.variable.value).labelsHidden()
                }
                Toggle("Secret", isOn: $field.variable.isSecret).toggleStyle(.checkbox)
                Button("Remove") { model.fields.removeAll { $0.id == field.id } }
            }
        }
        LabeledContent("Variables") {
            Button("Add Variable") { model.fields.append(AddConnectedTool.Field()) }
        }
    }

    @ViewBuilder private func signIn(_ plan: MCPSignIn.Plan, isWaiting: Bool) -> some View {
        Section {
            LabeledContent("Opens") {
                Text(verbatim: plan.host).haloTextStyle(HaloTokens.Typography.monoMeta).textSelection(.enabled)
            }
            if plan.needsClientID {
                TextField("Client ID", text: $model.clientID, prompt: Text("From the server’s developer settings"))
                    .disabled(isWaiting)
            }
        } header: {
            Text(Strings.signIn)
        } footer: {
            Text(isWaiting ? Strings.waiting : plan.needsClientID ? Strings.clientID : Strings.keeps)
        }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.title = "Choose a Program"
        panel.prompt = "Choose"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.unixExecutable, .script, .executable]
        panel.showsHiddenFiles = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        model.draft.address = url.path(percentEncoded: false)
    }
}
