import HaloCore
import Testing

@Suite struct AgentLogLineTests {
    @Test func linesCarryNamesCountsAndCodesOnly() {
        #expect(
            AgentLogLine.step(tool: .createNote, ok: true, milliseconds: 41) == "agent step tool=create_note ok=1 ms=41"
        )
        #expect(AgentLogLine.step(tool: nil, ok: false, milliseconds: -3) == "agent step tool=connected ok=0 ms=0")
        #expect(AgentLogLine.run(rounds: 3, steps: 2, cards: 1) == "agent run rounds=3 steps=2 cards=1")
        for reason in AgentLogLine.Refusal.allCases {
            #expect(AgentLogLine.refused(reason) == "agent refused reason=\(reason.rawValue)")
            #expect(reason.rawValue.allSatisfy { $0.isLetter })
        }
    }
}
