import Foundation
import HaloCore
import Testing

/// Nothing forgotten (add-agent-tools D9): every public writer of `LocalStore` is a tool, a later tool, a named
/// exception, one the owner asked for later ("not yet"), or not an owner's command. A new writer fails until someone
/// decides, and so does an entry whose writer is gone.
@Suite struct AgentToolCoverageTests {
    enum Decision: Equatable {
        /// A tool of this build, by `AgentToolName`.
        case tool(String)
        /// A tool of a later slice of add-agent-tools.
        case later(tool: String, slice: Int)
        case exception(Exception)
        /// The owner asked for editing notes and projects first; each tool costs prompt room on every question.
        case notYet
        /// Halo's own machinery: journals, recovery, indexes, reads with side effects, Ask's own records.
        case notOwnersCommand
    }

    enum Exception: String {
        case permanentDeletion, historyRemoval, redact, authorship, retentionAndSettings, importsAndExports
        case graphLayoutAndReview, memory, editorSave
        /// Undo and Put Back: the owner's way back from a change, Ask's included. Not in D9's list; decided here.
        case undoAndPutBack
        /// Only a person starts Always-on, and no model may start, change or erase what it heard (add-always-on D5).
        case alwaysOn
    }

    static let decisions: [String: Decision] = {
        var all: [String: Decision] = [:]
        func add(_ names: [String], _ decision: Decision) {
            for name in names {
                precondition(all[name] == nil, "\(name) is decided twice")
                all[name] = decision
            }
        }
        add(["createNote"], .tool(AgentToolName.createNote.rawValue))
        add(["commitNotes"], .tool(AgentToolName.addToNote.rawValue))
        add(["commitNote"], .later(tool: "edit_note", slice: 2))
        add(["renameFolder", "renameConversation", "renameMeeting"], .later(tool: "rename", slice: 2))
        add(["fileNotes", "createFolder"], .later(tool: "move_notes", slice: 2))
        add(
            ["trashNote", "trashMeeting", "trashConversation", "trashDictations"],
            .later(tool: "move_to_trash", slice: 2))
        add(["editMeetingSummaryLine"], .later(tool: "change_action_item", slice: 3))
        add(["createGraphIdentity", "createWorksAt", "confirmGraphAlias"], .later(tool: "save_person", slice: 3))
        add(["addWord", "addSnippet"], .later(tool: "save_word", slice: 3))
        add(["saveMemory"], .later(tool: "offer_to_remember", slice: 4))
        add(
            [
                "deleteNoteNow", "deleteTrashedNoteNow", "deleteTrashedItem", "deleteMeetingNow",
                "deleteConversationNow", "deleteAllConversationsNow", "deleteAllDictations", "deleteAllMeetingAudio",
                "deleteDictation", "deleteRecording", "emptyTrash", "deleteUnrememberedNote", "deleteAllWords",
                "deleteGraphIdentityNow", "discardDictation", "discardUntouchedNote", "discardUnreferencedAttachment",
            ], .exception(.permanentDeletion))
        add(["removeNoteHistory", "thinHistory"], .exception(.historyRemoval))
        add(["redactMeetingSegment"], .exception(.redact))
        add(["markNoteAsOwn"], .exception(.authorship))
        add(
            [
                "applyAskRetention", "applyDictationRetention", "applyMeetingRetention", "runRetention", "expireChats",
                "setFindsGraphNames", "useSemanticSpace", "setPropertyType",
            ], .exception(.retentionAndSettings))
        // Which servers Halo talks to and what each tool may do: a model that could change this could let itself out.
        add(
            [
                "addMCPServer", "removeMCPServer", "chooseMCPTool", "chooseAllMCPTools", "resetMCPToolChoices",
                "updateMCPTools",
            ], .exception(.retentionAndSettings))
        add(
            [
                "beginVaultImport", "finishVaultImport", "importSnippets", "importWords", "prepareVaultDictationExport",
                "prepareVaultExport", "promoteVaultExport", "discardVaultExport", "publishVaultExport",
                "forgetVaultSource", "confirmVaultRecovery", "reissueVaultRecovery",
                "pendingVaultRecoveryKey", "addAttachment",
            ], .exception(.importsAndExports))
        add(
            [
                "checkpointGraphLayout", "setGraphPin", "saveGraphNamedView", "deleteGraphNamedView",
                "openGraphNamedView", "graphNamedViews", "answerGraphInboxItem", "confirmGraphNameSuggestion",
                "dismissGraphNameSuggestion", "addGraphNameSuggestion", "removeGraphAlias", "grantCalendarGraphAccess",
                "revokeCalendarGraphAccess", "grantContactsGraphAccess", "revokeContactsGraphAccess",
                "stageCalendarGraph", "stageContactsGraph", "publishGraphSource", "quarantineCalendarGraph",
                "quarantineContactsGraph", "advanceGraphSourceCleanup", "beginCalendarGraphRefresh",
                "beginContactsGraphRefresh",
            ], .exception(.graphLayoutAndReview))
        add(
            [
                "endMemory", "changeMemory", "correctMemory", "setMemoryKind", "forgetMemory", "keepMemories",
                "unkeepMemories", "eraseRefusedMessage", "memoryForgetQuestion", "answerReplace", "heldDictations",
            ], .exception(.memory))
        add(["saveNote", "insertNote"], .exception(.editorSave))
        add(
            [
                "createHeard", "finishHeard", "addHeardDictation", "zeroHeard", "discardHeard", "applyHeardRetention",
                "trashAllHeard", "deleteAllHeardNow",
            ], .exception(.alwaysOn))
        add(
            [
                "undoChangeSet", "undoTurn", "undoStep", "undoReplacement", "undoTeachWords", "restoreNote",
                "restoreMeeting", "restoreConversation", "restoreDictations", "restoreNoteVersion",
                "restorePersonalization", "restorePreviousTranscript", "restoreReplacements", "restoreGraphIdentity",
                "setAIEditUndone",
            ], .exception(.undoAndPutBack))
        add(
            [
                "deleteFolder", "removeWords", "removeSnippets", "renameOthersSpeaker", "nameMeetingSpeakers",
                "renameGraphIdentity", "mergeGraphIdentity", "separateGraphIdentity", "forgetGraphIdentity",
                "trashGraphIdentity",
                "removeWorksAt", "endWorksAt", "editWord", "editSnippet", "setStarred", "dismissCandidate",
                "clearLearned", "clearWritingSigns", "teach", "teachWords", "addCandidateAsWord", "setCorrectedText",
                "nameNoteVersion",
                "trashAllConversations", "trashAllDictations", "setInPerson", "setMeetingLanguage",
                "linkMeetingCalendar", "branchConversationWithUndo", "prepareFinalTranscript",
            ], .notYet)
        add(
            [
                // Ask's own records and steps.
                "addVersion", "appendTurn", "beginReply", "finishReply", "branchConversation", "createConversation",
                "markInterruptedReplies", "registerAskMeetingInputs", "resetAskIndexedQuotes", "selectVersion",
                "setReplyEvidence", "stopUnadmittedReply", "updateReplyText", "blobData", "beginStep", "endStep",
                "registerAskOpenedItem",
                "saveStep",
                // Dictation journals and history.
                "beginDictationJournal", "finishDictationJournal", "historyDictation", "historyPublication",
                "insertDictation", "markUntranscribed", "retryDictation", "setDictationOutcome", "setDictationText",
                "dictationAudioCount", "dictationCount", "readFrames", "readSamples", "readSampleBuffer",
                "readMeetingPlaybackFrames", "writeRecording", "learn", "learnInField", "recordCandidate",
                "recordUse", "recordSnippetUse", "recordWritingSigns", "removeCorrectionSigns",
                // Meeting capture and processing.
                "beginMeetingJournal", "finishMeetingJournal", "insertMeeting", "insertLiveSegments", "replaceSegments",
                "addSpan", "commitFinalTranscript", "markFinalDone", "markFinalFailed", "setMeetingState",
                "setOthersCaptured", "recoverMeeting", "saveMeetingSummary", "createMeeting", "resumeMeeting",
                // The library itself.
                "open", "unlock", "vaultRecoveryStatus", "reindexNote", "attachmentData",
            ], .notOwnersCommand)
        return all
    }()

    @Test func everyPublicWriterIsDecided() throws {
        let writers = try Self.publicWriters()
        #expect(writers.count > 150, "the scan found too few writers to be right")
        let undecided = writers.subtracting(Self.decisions.keys).sorted()
        let gone = Set(Self.decisions.keys).subtracting(writers).sorted()
        #expect(undecided.isEmpty, "decide each new writer in AgentToolCoverageTests: \(undecided)")
        #expect(gone.isEmpty, "these writers are gone: \(gone)")
    }

    @Test func everyToolOfThisBuildWritesThroughADecidedWriter() {
        let tools = Set(Self.decisions.values.compactMap { if case .tool(let name) = $0 { name } else { nil } })
        let writing = Set(AgentToolName.allCases.filter(\.changes).map(\.rawValue))
        #expect(tools == writing)
        let later = Set(Self.decisions.values.compactMap { if case .later(let name, _) = $0 { name } else { nil } })
        #expect(later.isDisjoint(with: AgentToolName.allCases.map(\.rawValue)), "a later tool shipped: move it up")
    }

    /// Whatever `LocalStore+Heard` can write is Always-on's own, whichever name a later change gives it.
    @Test func noToolWritesWhatAlwaysOnHeard() throws {
        let heard = try Self.publicWriters().filter { $0.contains("Heard") }
        #expect(heard.count >= 8)
        for name in heard { #expect(Self.decisions[name] == .exception(.alwaysOn), "\(name)") }
    }

    /// The scan proves itself on a writer reached only through a private helper, and on a reader.
    @Test func theScanFollowsHelpers() throws {
        let writers = try Self.publicWriters()
        #expect(writers.contains("commitNote"))  // through commitNoteNow
        #expect(writers.contains("createNote") && writers.contains("trashNote"))
        #expect(writers.contains("createHeard"))  // through durableWrite
        #expect(!writers.contains("noteBody") && !writers.contains("steps"))
    }

    // MARK: Scan

    private struct Function {
        var isPublic: Bool
        /// The names that its body calls, as `name(` or `name {`.
        var callees: Set<String>
    }

    /// Public functions of `LocalStore` whose body writes: it calls `write`, `durableWrite`, `writeNote` or `withWrite`,
    /// or a function of `LocalStore` that does.
    static func publicWriters() throws -> Set<String> {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources/HaloData")
        var functions: [String: [Function]] = [:]
        let declaration = try NSRegularExpression(
            pattern:
                #"\n[ \t]*(?:@[\w()]+\s+)*((?:(?:public|private|fileprivate|internal|nonisolated|static|override|final)\s+)*)func\s+(\w+)"#
        )
        let owner = try NSRegularExpression(
            pattern:
                #"\n(?:public\s+|private\s+|fileprivate\s+)?(?:extension|actor|struct|enum|final class|class)\s+(\w+)"#)
        let call = try NSRegularExpression(pattern: #"\b(\w+)\s*[({]"#)
        let files = try FileManager.default.contentsOfDirectory(at: sources, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "swift" }
        for file in files {
            let text = try String(contentsOf: file, encoding: .utf8) as NSString
            let whole = NSRange(location: 0, length: text.length)
            let owners = owner.matches(in: text as String, range: whole)
            for match in declaration.matches(in: text as String, range: whole) {
                guard let type = owners.last(where: { $0.range.location < match.range.location }),
                    text.substring(with: type.range(at: 1)) == "LocalStore"
                else { continue }
                let name = text.substring(with: match.range(at: 2))
                let isPublic = text.substring(with: match.range(at: 1)).contains("public")
                let body = body(in: text, after: match.range.upperBound)
                let callees = Set(
                    call.matches(in: body, range: NSRange(location: 0, length: (body as NSString).length)).map {
                        (body as NSString).substring(with: $0.range(at: 1))
                    })
                functions[name, default: []].append(Function(isPublic: isPublic, callees: callees))
            }
        }
        var writing = Set(
            functions.filter {
                $0.value.contains { !$0.callees.isDisjoint(with: ["write", "durableWrite", "writeNote", "withWrite"]) }
            }
            .keys)
        var grew = true
        while grew {
            grew = false
            for (name, definitions) in functions where !writing.contains(name) {
                if definitions.contains(where: { !$0.callees.isDisjoint(with: writing) }) {
                    writing.insert(name)
                    grew = true
                }
            }
        }
        return writing.filter { functions[$0]?.contains(where: \.isPublic) == true }
    }

    private static func body(in text: NSString, after location: Int) -> String {
        let open = text.range(of: "{", range: NSRange(location: location, length: text.length - location))
        guard open.location != NSNotFound else { return "" }
        var depth = 0
        var index = open.location
        while index < text.length {
            switch text.character(at: index) {
            case 0x7B: depth += 1
            case 0x7D:
                depth -= 1
                if depth == 0 {
                    return text.substring(with: NSRange(location: open.location, length: index - open.location))
                }
            default: break
            }
            index += 1
        }
        return text.substring(from: open.location)
    }
}
