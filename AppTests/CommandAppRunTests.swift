import AppKit
import ApplicationServices
import Foundation
import HaloPlatform
import Testing

@testable import Halo

/// add-voice-commands tasks 2.7 and 3.1: a selection in TextEdit and in a Safari text area is replaced and undone, and
/// a draft is inserted at the cursor and taken out again, through the live path (the AX client, `CommandSelection`, `AppCommandTarget.apply`, the dictation's `TextInserter`), with no
/// model. Opt-in on an idle Mac with Accessibility for the test host and nothing typed meanwhile:
/// `TEST_RUNNER_HALO_COMMAND_APP_RUN=1 make test`. Never in CI. It works on scratch files in a temporary folder and
/// leaves their windows open, so no other document of TextEdit or Safari is touched.
@MainActor @Suite(.serialized, .timeLimit(.minutes(2))) struct CommandAppRunTests {
    static let enabled = ProcessInfo.processInfo.environment["HALO_COMMAND_APP_RUN"] == "1"
    static let message = "Hi Jon,\nhey can u send the plan by friday\nThanks"
    static let selected = "hey can u send the plan by friday"
    static let rewritten = "Could you send the plan by Friday?"
    static let draft = "Friday works for me."

    @Test func textEditReplacesAndUndoes() async throws {
        guard Self.enabled, AXIsProcessTrusted() else { return }
        let file = try Self.scratch("halo-command-run.txt", Self.message)
        try await run(file: file, bundleID: "com.apple.TextEdit")
    }

    @Test func aSafariTextAreaReplacesAndUndoes() async throws {
        guard Self.enabled, AXIsProcessTrusted() else { return }
        let page =
            "<!doctype html><title>Halo command run</title><textarea id=t autofocus rows=6 cols=60>"
            + Self.message + "</textarea><script>document.getElementById('t').focus()</script>"
        let file = try Self.scratch("halo-command-run.html", page)
        try await run(file: file, bundleID: "com.apple.Safari")
    }

    private func run(file: URL, bundleID: String) async throws {
        let appURL = try #require(NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID))
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        NSWorkspace.shared.open([file], withApplicationAt: appURL, configuration: configuration, completionHandler: nil)
        #expect(await eventually { !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty })
        let running = try #require(NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first)
        let pid = running.processIdentifier
        #expect(await eventually { NSWorkspace.shared.frontmostApplication?.processIdentifier == pid })

        let client = LiveAccessibilityClient()
        // Wait for the field to have the focus, then select the words a person would.
        var element: FocusedElement?
        for _ in 0..<100 {
            if case .focused(let focused) = await client.focusedTarget(pid: pid),
                let state = await client.readBack(token: focused.token), state.value.contains(Self.selected)
            {
                element = focused
                break
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        let field = try #require(element)
        let value = try #require(await client.readBack(token: field.token)).value
        let start = (value as NSString).range(of: Self.selected).location
        let range = start..<(start + Self.selected.utf16.count)
        #expect(await client.select(range, token: field.token))

        let inserter = TextInserter.live(
            sourceBundleID: Bundle.main.bundleIdentifier ?? "io.github.camkeith.halo", accessibility: client)
        let access = AppCommandTarget.Access.live(
            accessibility: client,
            insert: { text, target, borrow, proceed in
                let result = await inserter.insert(text, into: target, proceed: proceed, returnsClipboard: borrow)
                return .init(
                    outcome: result.outcome, restore: result.restore, clipboardNotRestored: result.clipboardNotRestored)
            },
            remove: { text, target, proceed in
                .init(outcome: await inserter.removeSelected(text, from: target, proceed: proceed).outcome)
            },
            typingAllowed: DictationWiring.typingAllowed, queue: inserter.queue)
        let app = try #require(access.frontmost())
        guard case .selected(let proof) = await access.read(app) else {
            Issue.record("the selection was not read in \(bundleID)")
            return
        }
        #expect(proof.text == Self.selected && proof.range == range)

        let target = AppCommandTarget(proof: proof, anchor: .zero)
        let outcome = await target.apply(Self.rewritten, access: access, hide: {}, isWanted: { true })
        #expect(outcome == .replaced(undoAt: start, verified: true), "\(bundleID)")
        let replaced = Self.message.replacingOccurrences(of: Self.selected, with: Self.rewritten)
        #expect(await client.readBack(token: field.token)?.value == replaced, "\(bundleID)")

        // Halo's Undo: select Halo's text again, check it, put the original back.
        let undone = await access.reselect(Self.rewritten, start, proof, access.frontmost())
        let fresh = try #require(undone, "Undo did not find Halo's text in \(bundleID)")
        // Undo borrows the clipboard, as the controller's does.
        let back = await access.insert(Self.selected, fresh, true) { true }.outcome
        #expect(back == .inserted(.verified) || back == .inserted(.unverified), "\(bundleID)")
        let token = try #require(fresh.element?.token)
        #expect(await client.readBack(token: token)?.value == Self.message, "\(bundleID)")

        // A draft with nothing selected, after the first line, and its Undo.
        #expect(await client.select(8..<8, token: token))
        guard case .empty(let caret) = await access.read(app) else {
            Issue.record("the cursor was not read in \(bundleID)")
            return
        }
        let place = AppCommandTarget(proof: caret, anchor: .zero)
        #expect(place.kind == .write && place.source.isEmpty)
        let inserted = await place.apply(Self.draft, access: access, hide: {}, isWanted: { true })
        #expect(inserted == .replaced(undoAt: 8, verified: true), "\(bundleID)")
        let selected = await access.reselect(Self.draft, 8, place.proof, access.frontmost())
        let draft = try #require(selected, "Undo did not find the draft in \(bundleID)")
        let removed = await access.remove(Self.draft, draft) { true }.outcome
        #expect(removed == .inserted(.verified), "\(bundleID)")
        #expect(await client.readBack(token: token)?.value == Self.message, "\(bundleID)")
    }

    private static func scratch(_ name: String, _ text: String) throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(
            "halo-command-run-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent(name)
        try text.write(to: file, atomically: true, encoding: .utf8)
        return file
    }
}
