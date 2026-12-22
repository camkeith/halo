import Foundation
import HaloCore
import Testing

/// Who may send what, and when the owner is asked first (add-agent-tools D6, D11).
@Suite struct MCPGrantsTests {
    private static func tool(
        _ choice: MCPToolChoice, changed: Bool = false, name: String = "create_issue", digest: String = "d1"
    ) -> MCPToolRecord {
        MCPToolRecord(
            serverID: "s1", name: name, description: "Makes one.", schema: #"{"type":"object"}"#, digest: digest,
            choice: choice, changed: changed)
    }

    @Test func theFirstCallOfAChatAsksWithThreeButtons() {
        let grants = MCPGrants()
        #expect(
            grants.need(for: Self.tool(.chat), chatID: "c1", hasReadOutsideText: false)
                == .ask([.allowInThisChat, .allowOnce, .dontAllow]))
    }

    @Test func allowInThisChatLetsTheNextCallGo() {
        var grants = MCPGrants()
        let tool = Self.tool(.chat)
        grants.allowInChat(tool, chatID: "c1")
        #expect(grants.need(for: tool, chatID: "c1", hasReadOutsideText: false) == .send)
        // Another chat, and another tool of the same server, still ask.
        #expect(grants.need(for: tool, chatID: "c2", hasReadOutsideText: false) != .send)
        #expect(grants.need(for: Self.tool(.chat, name: "other"), chatID: "c1", hasReadOutsideText: false) != .send)
    }

    @Test func allowOnceRecordsNothing() {
        var grants = MCPGrants()
        let tool = Self.tool(.chat)
        // Allow Once is the absence of a record, so the next call asks again.
        #expect(grants.allowsInChat(tool, chatID: "c1") == false)
        grants.allowInChat(tool, chatID: "c1")
        grants.forget(chatID: "c1")
        #expect(grants.need(for: tool, chatID: "c1", hasReadOutsideText: false) != .send)
    }

    @Test func outsideTextBringsTheCardBackForEverySetting() {
        var grants = MCPGrants()
        let always = Self.tool(.always)
        let chat = Self.tool(.chat)
        grants.allowInChat(chat, chatID: "c1")
        #expect(grants.need(for: always, chatID: "c1", hasReadOutsideText: false) == .send)
        #expect(
            grants.need(for: always, chatID: "c1", hasReadOutsideText: true) == .ask([.allowOnce, .dontAllow]))
        #expect(
            grants.need(for: chat, chatID: "c1", hasReadOutsideText: true) == .ask([.allowOnce, .dontAllow]))
    }

    @Test func askEveryTimeNeverRemembers() {
        var grants = MCPGrants()
        let tool = Self.tool(.every)
        grants.allowInChat(tool, chatID: "c1")
        #expect(grants.need(for: tool, chatID: "c1", hasReadOutsideText: false) == .ask([.allowOnce, .dontAllow]))
    }

    @Test func anOffOrChangedToolSendsNothingAndTellsTheModelWhy() {
        let grants = MCPGrants()
        guard case .refuse(let off) = grants.need(for: Self.tool(.off), chatID: "c1", hasReadOutsideText: false)
        else { return #expect(Bool(false), "an off tool must be refused") }
        #expect(off.contains("turned that tool off"))
        guard
            case .refuse(let changed) = grants.need(
                for: Self.tool(.always, changed: true), chatID: "c1", hasReadOutsideText: false)
        else { return #expect(Bool(false), "a changed tool must be refused") }
        #expect(changed.contains("changed"))
    }

    @Test func aChangedToolDoesNotInheritAnOldPermission() {
        var grants = MCPGrants()
        grants.allowInChat(Self.tool(.chat, digest: "d1"), chatID: "c1")
        // The digest is part of the key, so the same name with new words is a new tool.
        #expect(grants.allowsInChat(Self.tool(.chat, digest: "d2"), chatID: "c1") == false)
    }

    @Test func quitOfflineAndARemovedServerEndEveryPermission() {
        var grants = MCPGrants()
        grants.allowInChat(Self.tool(.chat), chatID: "c1")
        grants.forget(serverID: "other")
        #expect(!grants.isEmpty)
        grants.forget(serverID: "s1")
        #expect(grants.isEmpty)
        grants.allowInChat(Self.tool(.chat), chatID: "c1")
        grants.forgetAll()
        #expect(grants.isEmpty)
    }

    @Test func aCardWaitsFiveMinutes() {
        #expect(MCPGrants.waitSeconds == 300)
    }

    /// Nobody knows whether the last call worked, so the next one could do the same thing twice.
    @Test func afterAnUnknownOutcomeEverySettingAsks() {
        var grants = MCPGrants()
        grants.allowInChat(Self.tool(.chat), chatID: "c1")
        for choice in [MCPToolChoice.chat, .every, .always] {
            #expect(
                grants.need(for: Self.tool(choice), chatID: "c1", hasReadOutsideText: false, lastCallUnknown: true)
                    == .ask([.allowOnce, .dontAllow]))
        }
        var absent = Self.tool(.always)
        absent.isAbsent = true
        guard case .refuse = grants.need(for: absent, chatID: "c1", hasReadOutsideText: false) else {
            return #expect(Bool(false), "an absent tool must be refused")
        }
    }
}
