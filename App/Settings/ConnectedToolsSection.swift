import AppKit
import HaloCore
import HaloUI
import SwiftUI

/// Settings › Ask › Connected tools (add-agent-tools D11, tasks 5.7 and 6.2): the servers the owner added, what each
/// tool may do, and Add. `ConnectedToolsHost` reads the live model; the fixtures build the same rows by hand.
struct ConnectedToolsSection: View {
    struct Row: Identifiable, Equatable {
        var id: String
        var name: String
        var address: String
        var kind = MCPServerKind.http
        var status = ConnectedTools.Status.idle
        var isSignedIn = false
        var tools: [MCPToolRecord] = []

        /// The line under the address. A changed tool is named before anything that works.
        func state(isOffline: Bool) -> String {
            if isOffline { return MCPFailure.offline.sentence }
            switch status {
            case .connecting: return kind == .program ? "Starting…" : "Connecting…"
            case .failed(let sentence): return sentence
            case .signedOut: return "Signed out. Sign in to use it again."
            case .idle: break
            }
            let changed = tools.count { $0.changed }
            if changed > 0 { return "\(changed) changed. Check \(changed == 1 ? "it" : "them") again." }
            return tools.count == 1 ? "1 tool" : "\(tools.count) tools"
        }
    }

    struct Actions {
        var add: @MainActor () -> Void = {}
        var choose: @MainActor (MCPToolChoice, MCPToolRecord) -> Void = { _, _ in }
        var chooseAll: @MainActor (MCPToolChoice, Row) -> Void = { _, _ in }
        var checkAgain: @MainActor (Row) -> Void = { _ in }
        var signIn: @MainActor (Row) -> Void = { _ in }
        var signOut: @MainActor (Row) -> Void = { _ in }
        var remove: @MainActor (Row) -> Void = { _ in }
    }

    enum Strings {
        static let title = "Connected tools"
        static let empty = "None. Add a server to let Ask use its tools."
        static let footer =
            "Leaves this Mac: a connected tool receives what Ask sends it, and its own terms apply. Halo shows you each first call in a chat, and every call after it has read text that you did not write."
        static func removeTitle(_ name: String) -> String { "Remove “\(name)”?" }
        static let removeMessage =
            "Ask can no longer use its tools. Halo deletes its token from the keychain. What the server already received stays with it."
    }

    let rows: [Row]
    let isOffline: Bool
    var problem: String?
    let actions: Actions
    @State private var open: Set<String>
    @State private var removing: Row?

    init(
        rows: [Row], isOffline: Bool, problem: String? = nil, actions: Actions = Actions(), open: Set<String> = []
    ) {
        self.rows = rows
        self.isOffline = isOffline
        self.problem = problem
        self.actions = actions
        _open = State(initialValue: open)
    }

    var body: some View {
        Section {
            if rows.isEmpty { Text(Strings.empty).foregroundStyle(HaloTokens.Color.ink2.color) }
            ForEach(rows) { row in
                server(row)
                if open.contains(row.id) { ForEach(row.tools, id: \.name) { tool($0) } }
            }
            LabeledContent("") { Button("Add…", action: actions.add).disabled(isOffline) }
            if let problem { Text(problem).font(.footnote) }
        } header: {
            Text(Strings.title)
        } footer: {
            Text(Strings.footer)
        }
        .sheet(item: $removing) { row in
            HaloDestructiveConfirmation(
                title: Strings.removeTitle(row.name), message: Strings.removeMessage, confirmTitle: "Remove",
                cancel: { removing = nil },
                confirm: {
                    removing = nil
                    actions.remove(row)
                })
        }
    }

    private func server(_ row: Row) -> some View {
        LabeledContent {
            HStack(spacing: HaloTokens.Spacing.sm) {
                if row.status == .signedOut, ConnectedToolsOffer.signIn() {
                    Button("Sign In…") { actions.signIn(row) }.disabled(isOffline)
                }
                Menu("Options") {
                    Button("Check Again") { actions.checkAgain(row) }.disabled(isOffline || row.status == .connecting)
                    Menu("Set All To") {
                        ForEach(MCPToolChoice.allCases, id: \.self) { choice in
                            Button(choice.title) { actions.chooseAll(choice, row) }
                        }
                    }
                    if row.isSignedIn { Button("Sign Out") { actions.signOut(row) } }
                    Divider()
                    Button("Remove…") { removing = row }
                }
                .fixedSize()
                .accessibilityLabel("Options for \(row.name)")
                if !row.tools.isEmpty {
                    Button(open.contains(row.id) ? "Hide Tools" : "Show Tools") { toggle(row.id) }
                        .accessibilityLabel(
                            open.contains(row.id) ? "Hide the tools of \(row.name)" : "Show the tools of \(row.name)")
                }
            }
        } label: {
            VStack(alignment: .leading, spacing: HaloTokens.Spacing.xxs) {
                Text(verbatim: MCPSendCard.visible(row.name))
                Text(verbatim: MCPSendCard.visible(row.address)).haloTextStyle(HaloTokens.Typography.monoMeta)
                    .foregroundStyle(HaloTokens.Color.ink2.color).lineLimit(1).truncationMode(.middle)
                    .help(row.address)
                Text(row.state(isOffline: isOffline)).font(.footnote).foregroundStyle(HaloTokens.Color.ink2.color)
            }
            .accessibilityElement(children: .combine)
        }
    }

    private func toggle(_ id: String) { open.formSymmetricDifference([id]) }

    /// A changed tool is off whatever its choice says, so the picker shows Off until the owner picks again.
    private func tool(_ tool: MCPToolRecord) -> some View {
        let isTooLarge = MCPOffer.isTooLarge(tool)
        return LabeledContent {
            if isTooLarge {
                Text("Off")
            } else {
                Picker(
                    tool.name,
                    selection: Binding(
                        get: { tool.changed ? .off : tool.choice }, set: { actions.choose($0, tool) })
                ) {
                    ForEach(MCPToolChoice.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .labelsHidden().fixedSize()
            }
        } label: {
            VStack(alignment: .leading, spacing: HaloTokens.Spacing.xxs) {
                Text(verbatim: tool.name).haloTextStyle(HaloTokens.Typography.monoCode)
                if tool.changed || isTooLarge {
                    Text(isTooLarge ? MCPOffer.tooLargeText : "Changed. Check it again.").font(.footnote)
                }
                // The server's own words. After a change the owner has to be able to read all of them.
                Text(verbatim: MCPSendCard.visible(tool.description, atMost: 2_000))
                    .font(.footnote).foregroundStyle(HaloTokens.Color.ink2.color)
                    .lineLimit(tool.changed ? nil : 3).fixedSize(horizontal: false, vertical: true)
            }
            .padding(.leading, HaloTokens.Spacing.lg)
        }
    }
}

/// The section over the live model, with its sheet.
struct ConnectedToolsHost: View {
    let tools: ConnectedTools
    @State private var adding: AddConnectedTool?
    @State private var problem: String?

    static func rows(_ tools: ConnectedTools) -> [ConnectedToolsSection.Row] {
        tools.entries.map { entry in
            .init(
                id: entry.id, name: entry.server.name, address: entry.server.address, kind: entry.server.kind,
                status: tools.status(of: entry.id), isSignedIn: tools.signedIn.contains(entry.id), tools: entry.tools)
        }
    }

    var body: some View {
        ConnectedToolsSection(
            rows: Self.rows(tools), isOffline: tools.isOffline, problem: problem,
            actions: .init(
                add: { adding = AddConnectedTool(tools: tools) },
                choose: { choice, tool in Task { await tools.choose(choice, for: tool) } },
                chooseAll: { choice, row in
                    Task { problem = await tools.chooseAll(choice, of: row.id, seen: row.tools) }
                },
                checkAgain: { row in Task { await tools.checkAgain(row.id) } },
                signIn: { row in
                    let sheet = AddConnectedTool(tools: tools, existing: row.id)
                    adding = sheet
                    sheet.planSignIn()
                },
                signOut: { tools.signOut($0.id) },
                remove: { row in Task { problem = await tools.remove(row.id) } })
        )
        .sheet(item: $adding) { sheet in
            ConnectedToolsAddSheet(
                model: sheet,
                close: {
                    sheet.stop()
                    adding = nil
                })
        }
    }
}
