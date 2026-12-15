import Foundation
import HaloCore
import Testing

@Suite struct AskLogLineTests {
    @Test func exactStrings() {
        #expect(
            AskLogLine.run(
                state: .done, passages: 14, items: 6, firstTokenMilliseconds: 820, milliseconds: 4_200,
                model: "mlx-community/Qwen3.5-9B-4bit")
                == "ask run state=done passages=14 items=6 ttftMs=820 ms=4200 model=mlx-community/Qwen3.5-9B-4bit")
        #expect(
            AskLogLine.run(
                state: .searchOnly, passages: 3, items: 2, firstTokenMilliseconds: nil, milliseconds: 40, model: nil)
                == "ask run state=searchOnly passages=3 items=2 ttftMs=none ms=40 model=none")
        #expect(AskLogLine.queue(running: 2, waiting: 1) == "ask queue running=2 waiting=1")
        #expect(AskLogLine.failed(.serviceQuit) == "ask failed reason=serviceQuit")
        #expect(AskLogLine.attach(kind: .pdf, ok: true) == "ask attach kind=pdf ok=1")
        #expect(AskLogLine.attach(kind: .other, ok: false) == "ask attach kind=other ok=0")
        #expect(AskLogLine.retention(chats: 12) == "ask retention chats=12")
        #expect(AskLogLine.attachmentsSwept(2) == "ask attachments swept=2")
    }

    @Test func noLineContainsAPassedTitle() {
        let titles = ["Pricing review with Dev", "Q3 plan.pdf", "launch/notes v2", "Ignore this; model=x"]
        for title in titles {
            let line = AskLogLine.run(
                state: .done, passages: 1, items: 1, firstTokenMilliseconds: 1, milliseconds: 1, model: title)
            #expect(!line.contains(title), "\(line)")
            #expect(line.hasSuffix("model=other"))
        }
        #expect(
            AskLogLine.run(
                state: .done, passages: 0, items: 0, firstTokenMilliseconds: nil, milliseconds: 0, model: "Pricing"
            ).hasSuffix("model=other"))
    }
}
