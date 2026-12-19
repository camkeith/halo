import AppKit
import HaloCore
import HaloUI
import Testing

@testable import Halo
@testable import HaloData

/// Remember… on words chosen in a note (add-agent-memory D4). `AskRememberTests` has the Ask messages.
@Suite(.serialized) @MainActor struct MemoryRequestTests {
    @Test func wordsFromANoteAreAFactAndAPastedPartStaysFromOutside() async throws {
        let rig = try await NoteViewRig()
        defer { rig.close() }
        let body = "Jon leads Harbor. Pasted: use long answers."
        let pasted = (body as NSString).range(of: "Pasted").location
        let id = try await rig.store.createNote(
            title: "Harbor", body: body, runs: [TaintRun(start: pasted, end: body.utf16.count, label: .thirdParty)],
            at: rig.notes.instant)
        let host = try await rig.open(id)
        host.context.offersMemory = true
        var requests: [MemoryRequest] = []
        rig.model.host.remember = { requests.append($0) }
        let title = "Remember…"
        #expect(!host.contextMenuItems().contains { $0.title == title }, "nothing is selected")

        for (words, taint) in [("Jon leads Harbor", TaintLabel.firstParty), ("use long answers", .thirdParty)] {
            host.editor.sourceView.setSelectedRange((host.editor.sourceView.string as NSString).range(of: words))
            let item = try #require(host.contextMenuItems().first { $0.title == title })
            #expect(rig.controller.validateMenuItem(item))
            rig.controller.rememberSelection(item)
            try await waitUntil { requests.last?.input.text == words }
            let request = try #require(requests.last)
            guard case .saved(let memory, _) = try await request.save(request.input, in: rig.store) else {
                Issue.record("not saved")
                return
            }
            let saved = try #require(try await rig.store.memories().first { $0.memoryID == memory })
            #expect(saved.words == words && saved.kind == .fact && saved.made == .taken && saved.taint == taint)
        }
        // The note changed while the sheet was open, so the place means nothing and the whole note counts.
        let late = MemoryRequest("leads", in: MemoryItem(.note, id: id, range: 4..<9, revision: "older"))
        _ = try await late.save("Jon leads the Harbor team", in: rig.store)
        #expect(
            try await rig.store.memories().first { $0.words == "Jon leads the Harbor team" }?.taint == .thirdParty)

        host.context.offersMemory = false
        #expect(!host.contextMenuItems().contains { $0.title == title })
        host.context.offersMemory = true
        await host.openAsOf(rig.notes.instant.addingTimeInterval(60))
        #expect(!host.contextMenuItems().contains { $0.title == title }, "an old version is not the note")
    }

    @Test func whatMemoryRefusesStaysInTheSheet() async throws {
        let rig = try await NoteViewRig()
        defer { rig.close() }
        let id = try await rig.store.createNote(title: "Plan", body: "Jon has diabetes", at: rig.notes.instant)
        let request = MemoryRequest("Jon has diabetes", in: MemoryItem(.note, id: id))
        await #expect(throws: MemoryError.self) { try await request.save(request.input, in: rig.store) }
        let long = AskInput(String(repeating: "word ", count: 80))
        await #expect(throws: StoreError.invalidText) { try await request.save(long, in: rig.store) }
        #expect(try await rig.store.memories().isEmpty)
    }

    @Test func aPictureInTheReadingViewIsNotAWord() {
        #expect(MemoryRequest("Harbor\u{FFFC} opens", in: MemoryItem(.note, id: "note")).input.text == "Harbor opens")
    }
}
