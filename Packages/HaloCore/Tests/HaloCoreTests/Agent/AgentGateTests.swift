import Foundation
import HaloCore
import Testing

/// What runs at once and what waits for the owner (add-agent-tools D6), and which words count as the owner's.
@Suite struct AgentGateTests {
    private static func version(_ text: String, _ origins: [AskInputSpan]) -> AskVersion {
        AskVersion(
            turnID: "t", ordinal: 1, text: text, origins: origins, sentAt: Date(timeIntervalSince1970: 0),
            lookIn: AskScope(shipped: [.notes]))
    }

    /// One message the owner typed whole.
    private static func typed(_ text: String) -> AskVersion {
        version(text, [AskInputSpan(0..<text.utf16.count, .typed)])
    }

    private static func run(outside: Bool) -> AgentRun {
        AgentRun(passages: [], outside: outside)
    }

    private static func decide(
        _ tool: AgentToolName, target: [AgentGate.Item] = [], newNames: [String] = [], outside: Bool,
        words: AgentOwnWords, run: AgentRun? = nil
    ) -> AgentGate.Decision {
        AgentGate.decide(
            call: tool, target: target, newNames: newNames, run: run ?? Self.run(outside: outside), ownWords: words)
    }

    // MARK: The table of D6

    /// Adds destroy nothing, are labelled and have Undo, so they run whatever the answer has read.
    @Test(arguments: [AgentToolName.createNote, .addToNote])
    func anAddRunsAtOnce(tool: AgentToolName) {
        let words = AgentOwnWords(path: [Self.typed("write something down")])
        #expect(Self.decide(tool, outside: false, words: words) == .run)
        #expect(Self.decide(tool, outside: true, words: words) == .run)
    }

    /// A read is never a change.
    @Test(arguments: [AgentToolName.searchLibrary, .openItem, .listItems, .findMemories])
    func aReadRunsAtOnce(tool: AgentToolName) {
        #expect(Self.decide(tool, outside: true, words: AgentOwnWords(parts: [])) == .run)
    }

    /// Without outside text a change runs, named or not.
    @Test(arguments: [
        AgentToolName.editNote, .rename, .moveNotes, .tagNotes, .moveToTrash, .changeActionItem,
    ])
    func aChangeRunsAtOnceWithoutOutsideText(tool: AgentToolName) {
        let words = AgentOwnWords(path: [Self.typed("tidy up")])
        let target = [AgentGate.Item(name: "Harbor plan")]
        #expect(Self.decide(tool, target: target, outside: false, words: words) == .run)
        #expect(Self.decide(tool, target: target, outside: true, words: words) == .card)
    }

    /// Remember always waits, whatever the answer read (D6, D10).
    @Test func rememberAlwaysWaits() {
        let words = AgentOwnWords(path: [Self.typed("I live in Lisbon")])
        #expect(Self.decide(.offerToRemember, newNames: [], outside: false, words: words) == .card)
        #expect(Self.decide(.offerToRemember, newNames: [], outside: true, words: words) == .card)
    }

    // MARK: Naming

    @Test func theOwnersOwnWordsNameTheItem() {
        let words = AgentOwnWords(path: [Self.typed("rename Harbor plan to Moving plan")])
        #expect(
            Self.decide(
                .rename, target: [.init(name: "Harbor plan")], newNames: ["Moving plan"], outside: true, words: words)
                == .run)
        // The new name is the model's own choice, so it waits even though the target was named.
        #expect(
            Self.decide(
                .rename, target: [.init(name: "Harbor plan")], newNames: ["Bay plan"], outside: true, words: words)
                == .card)
        #expect(
            Self.decide(.moveToTrash, target: [.init(name: "Harbor plan")], outside: true, words: words) == .run)
        #expect(Self.decide(.moveToTrash, target: [.init(name: "Jon's notes")], outside: true, words: words) == .card)
    }

    /// Without outside text a name of the model's own choice runs too: the owner asked for it, and Undo is there.
    @Test(arguments: [AgentToolName.rename, .moveNotes, .tagNotes])
    func aNewNameOfTheModelRunsWithoutOutsideText(tool: AgentToolName) {
        let words = AgentOwnWords(path: [Self.typed("give Harbor plan a better place")])
        let target = [AgentGate.Item(name: "Harbor plan")]
        #expect(Self.decide(tool, target: target, newNames: ["Dock list"], outside: false, words: words) == .run)
        #expect(Self.decide(tool, target: target, newNames: ["Dock list"], outside: true, words: words) == .card)
        #expect(Self.decide(tool, target: target, newNames: ["place"], outside: true, words: words) == .run)
    }

    /// People, words and snippets are saved as the owner's own (D7), so a name the owner never said waits even when
    /// nothing outside was read (tasks 3.3 and 3.4).
    @Test func aPersonOrAWordMustBeTheOwnersWordsInEveryRun() {
        let words = AgentOwnWords(path: [Self.typed("spell it Kestrel, not Castrol")])
        #expect(Self.decide(.saveWord, newNames: ["Kestrel"], outside: true, words: words) == .run)
        #expect(Self.decide(.saveWord, newNames: ["Kestrel"], outside: false, words: words) == .run)
        #expect(Self.decide(.saveWord, newNames: ["Peregrine"], outside: false, words: words) == .card)
        #expect(Self.decide(.savePerson, newNames: ["Jon Bell"], outside: false, words: words) == .card)
    }

    /// Halo changed it earlier in this chat, so "now rename it" works without the title being said.
    @Test func whatHaloChangedEarlierCountsAsNamed() {
        let words = AgentOwnWords(path: [Self.typed("now put it in Projects")])
        let target = [AgentGate.Item(name: "Moving plan", isChangedEarlier: true)]
        #expect(Self.decide(.moveNotes, target: target, newNames: ["Projects"], outside: true, words: words) == .run)
        // A folder name the owner never said is the model's own, so that call waits.
        #expect(Self.decide(.moveNotes, target: target, newNames: ["Archive"], outside: true, words: words) == .card)
        // Without the earlier change the title alone is not in the owner's words.
        #expect(
            Self.decide(
                .moveNotes, target: [.init(name: "Moving plan")], newNames: ["Projects"], outside: true, words: words)
                == .card)
    }

    /// Ask About This and @ name an item too (D15).
    @Test func theMessageCanNameItWithAChip() {
        let words = AgentOwnWords(path: [Self.typed("tidy this up")])
        #expect(
            Self.decide(
                .editNote, target: [.init(name: "Harbor plan", isNamedInMessage: true)], outside: true, words: words)
                == .run)
    }

    /// Every item of a bulk call must be named, or the whole call waits.
    @Test func oneUnnamedItemMakesTheWholeCallWait() {
        let words = AgentOwnWords(path: [Self.typed("trash Harbor plan and Moving plan")])
        let both = [AgentGate.Item(name: "Harbor plan"), AgentGate.Item(name: "Moving plan")]
        #expect(Self.decide(.moveToTrash, target: both, outside: true, words: words) == .run)
        #expect(
            Self.decide(.moveToTrash, target: both + [.init(name: "Jon's list")], outside: true, words: words)
                == .card)
    }

    // MARK: What is not the owner's words

    @Test func wordsFromSomewhereElseDoNotName() {
        let pasted = Self.version(
            "please handle Harbor plan",
            [AskInputSpan(0..<13, .typed), AskInputSpan(13..<25, .outside)])
        #expect(!AgentOwnWords(path: [pasted]).contains("Harbor plan"))
        #expect(AgentOwnWords(path: [pasted]).contains("please handle"))
        // A message with no marks at all is of unknown origin, so none of it is the owner's.
        #expect(!AgentOwnWords(path: [Self.version("Harbor plan", [])]).contains("Harbor plan"))
    }

    /// Halo's own answers and the facts Memory holds are not the owner naming anything: only messages are read.
    @Test func onlyTheOwnersMessagesCount() {
        let path = [Self.typed("what did we decide")]
        #expect(!AgentOwnWords(path: path).contains("Harbor plan"))
    }

    /// Another branch of the chat is not on the selected path, so its words are not there.
    @Test func anUnselectedBranchIsNotRead() throws {
        var thread = AskThread.start(
            text: "trash Harbor plan", origins: [AskInputSpan(0..<17, .typed)], lookIn: AskScope(shipped: [.notes]),
            at: Date(timeIntervalSince1970: 0))
        let original = try #require(thread.turns.first?.selectedVersionID)
        _ = thread.edit(
            versionID: original, text: "what is in my library", origins: [AskInputSpan(0..<21, .typed)],
            at: Date(timeIntervalSince1970: 1))
        let words = AgentOwnWords(path: thread.selectedPath())
        #expect(words.contains("library"))
        #expect(!words.contains("Harbor plan"))
    }

    // MARK: Folding and word boundaries

    @Test func namesMatchWholeWordsWithCaseFolded() {
        // A note called "Plan" is not named by "planning" (task 2.1).
        let planning = AgentOwnWords(path: [Self.typed("I was planning a trip today")])
        #expect(!planning.contains("Plan"))
        #expect(planning.contains("TRIP"))
        // Case is folded and a run of whitespace counts as one space, as `TitleKey` folds a title.
        let plan = AgentOwnWords(path: [Self.typed("the HARBOR  PLAN is ready")])
        #expect(plan.contains("harbor plan"))
        #expect(!plan.contains("lan"))
        #expect(!plan.contains("harbor plans"))
    }

    @Test func namesInOtherLanguagesMatch() {
        #expect(AgentOwnWords(path: [Self.typed("benenne Übergabe um")]).contains("übergabe"))
        #expect(AgentOwnWords(path: [Self.typed("renomme la Réunion café")]).contains("Réunion café"))
        // A script without spaces writes no boundary, so any position counts.
        #expect(AgentOwnWords(path: [Self.typed("会議メモを消して")]).contains("会議メモ"))
        #expect(!AgentOwnWords(path: [Self.typed("renomme la Réunion")]).contains("Reunion"))
    }

    @Test func anEmptyNameNamesNothing() {
        let words = AgentOwnWords(path: [Self.typed("do something")])
        #expect(!words.contains(""))
        #expect(!words.contains("   "))
        #expect(AgentOwnWords(parts: []).isEmpty)
    }

    // MARK: Limits

    @Test func oneCallTakesAtMostFiftyItems() {
        let words = AgentOwnWords(path: [Self.typed("trash them")])
        let items = (0..<51).map { AgentGate.Item(name: "note \($0)") }
        guard
            case .refuse(let error, let reason) = Self.decide(.moveToTrash, target: items, outside: false, words: words)
        else { return #expect(Bool(false), "51 items must be refused") }
        #expect(reason == .tooManyItems)
        #expect(error.message.contains("51 items"))
        #expect(Self.decide(.moveToTrash, target: Array(items.prefix(50)), outside: false, words: words) == .run)
    }

    @Test func oneCardPerToolAndThreeInOneReply() {
        let words = AgentOwnWords(parts: [])
        var run = Self.run(outside: true)
        #expect(Self.decide(.rename, target: [.init(name: "A")], outside: true, words: words, run: run) == .card)
        run.opened(card: .rename)
        guard
            case .refuse(_, let again) = Self.decide(
                .rename, target: [.init(name: "A")], outside: true, words: words, run: run)
        else { return #expect(Bool(false), "a second rename card must be refused") }
        #expect(again == .tooManyCards)
        run.opened(card: .moveToTrash)
        run.opened(card: .tagNotes)
        #expect(run.cardCount == AgentRun.maximumCards)
        guard
            case .refuse(_, let full) = Self.decide(
                .moveNotes, target: [.init(name: "A")], outside: true, words: words, run: run)
        else { return #expect(Bool(false), "a fourth card must be refused") }
        #expect(full == .tooManyCards)
    }

    /// A refused call tells the model one sentence and nothing else happens.
    @Test func everyToolIsClassified() {
        for tool in AgentToolName.allCases {
            switch tool.waiting {
            case .never: #expect(!tool.changes || tool == .createNote || tool == .addToNote, "\(tool.rawValue)")
            case .whenNotNamed: #expect(tool.changes, "\(tool.rawValue)")
            case .always: #expect(tool == .offerToRemember)
            }
        }
    }
}
