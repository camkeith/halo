import AppKit
import HaloCore
import HaloPlatform
import HaloUI
import Testing

@testable import Halo

/// The panel's window follows the height of its view. When a command of about three lines had its result, or one of two
/// lines was stopped, the two chased each other without end and Halo stopped answering (2026-12-22).
@MainActor @Suite(.serialized) struct CommandPanelSizeTests {
    private static let words =
        "make the third paragraph a little friendlier and shorter for Jon and Cameron because they read it on a phone and "

    @Test(arguments: [30, 90, 120, 150, 220, 300], [false, true])
    func aCommandOfAnyLengthSettles(length: Int, stops: Bool) async throws {
        let mail = FrontmostApp(pid: 4_000, bundleID: "com.apple.mail", name: "Mail", bundleURL: nil)
        let ax = AppCommandTests.FieldAX(
            value: "Hi Jon,\nhey can u send the plan by friday\nThanks", selected: "hey can u send the plan by friday")
        let reply = FakeModelService.reply("<rewrite>Could you send the plan by Friday?</rewrite>")
        let runner = CommandRunner(
            .init(
                service: FakeModelService([stops ? FakeModelService.hang() : reply]),
                model: { .ready(ModelRegistry.qwen35_9B) }, contextTokens: 16_000,
                sleep: { _ in try Task.checkCancellation() }))
        var resizes = 0
        let controller = CommandController(
            runner: runner,
            dependencies: .init(
                capture: { .elsewhere }, postNotice: { _, _ in }, openModels: {}, copy: { _ in true },
                visibleFrame: { _ in
                    // Asked before every resize. No screen ends a loop, so this test fails and does not hang.
                    resizes += 1
                    return resizes > 200 ? nil : CGRect(x: 0, y: 0, width: 1440, height: 900)
                },
                present: { _ in }, isPanelKey: { _ in false }, announce: { _ in },
                apps: .live(
                    accessibility: ax, insert: { _, _, _, _ in .init(outcome: .cancelled) },
                    typingAllowed: { _ in true },
                    queue: InsertionQueue(), frontmost: { mail }, ownWindow: OwnWindowText(pid: 1) { nil })))
        defer { controller.close() }
        let id = UUID()
        controller.began(id)
        controller.heard(
            CommandUtterance(
                sessionID: id, words: String(String(repeating: Self.words, count: 3).prefix(length)), language: .en))
        await controller.settle()
        try await Task.sleep(for: .milliseconds(200))
        if stops { controller.stop() } else { await runner.settle() }
        try await Task.sleep(for: .milliseconds(200))
        #expect(resizes > 0)
        #expect(resizes < 30, "\(resizes) resizes for \(length) characters")
    }
}
