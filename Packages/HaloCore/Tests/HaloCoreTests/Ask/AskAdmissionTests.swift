import Foundation
import HaloCore
import Testing

@Suite struct AskAdmissionTests {
    @Test func capsByTier() {
        #expect(AskAdmission<String>.cap(for: .essentials) == 1)
        #expect(AskAdmission<String>.cap(for: .gigabytes16) == 2)
        #expect(AskAdmission<String>.cap(for: .gigabytes24) == 3)
        #expect(AskAdmission<String>.cap(for: .gigabytes32) == 3)
        #expect(AskAdmission<String>.cap(for: .gigabytes48) == 4)
        #expect(AskAdmission<String>(tier: .gigabytes32).cap == 3)
    }

    @Test func firstInFirstOut() {
        var admission = AskAdmission<String>(cap: 2)
        for id in ["a", "b", "c", "d"] { admission.enqueue(id) }
        #expect(admission.start() == ["a", "b"])
        #expect(admission.running == ["a", "b"])
        #expect(admission.position(of: "c") == 1)
        #expect(admission.position(of: "d") == 2)
        #expect(admission.position(of: "a") == nil)
        admission.finish("b")
        #expect(admission.start() == ["c"])
        #expect(admission.position(of: "d") == 1)
        #expect(admission.start().isEmpty)
    }

    @Test func startsAfter() {
        var admission = AskAdmission<String>(cap: 2)
        for id in ["a", "b", "c", "d", "e"] { admission.enqueue(id) }
        _ = admission.start()
        #expect(admission.startsAfter(of: "c") == "a")
        #expect(admission.startsAfter(of: "d") == "b")
        #expect(admission.startsAfter(of: "e") == "c")
        #expect(admission.startsAfter(of: "a") == nil)
    }

    @Test func cancelLeavesTheQueue() {
        var admission = AskAdmission<String>(cap: 1)
        for id in ["a", "b", "c"] { admission.enqueue(id) }
        _ = admission.start()
        admission.cancel("b")
        #expect(admission.queued == ["c"])
        admission.cancel("a")
        #expect(admission.start() == ["c"])
    }

    @Test func enqueueIsIdempotent() {
        var admission = AskAdmission<String>(cap: 1)
        admission.enqueue("a")
        admission.enqueue("a")
        _ = admission.start()
        admission.enqueue("a")
        #expect(admission.queued.isEmpty)
        #expect(admission.running == ["a"])
    }
}
