import AppKit
import ScreenCaptureKit
import Testing

@testable import Halo

/// `captureForCheck`'s branches with a scripted capture and an injected Space answer, so no test needs a screen
/// (fix-test-stability D6).
@MainActor @Suite struct WindowCaptureCheckTests {
    /// The capture's scripted answers, one per call, and how many calls it took.
    @MainActor final class Script {
        enum Step {
            case fail(any Error)
            case image(CGImage)
        }

        private var steps: [Step]
        private(set) var calls = 0

        init(_ steps: [Step]) { self.steps = steps }

        func capture(_: NSWindow) throws -> CGImage {
            calls += 1
            switch steps.removeFirst() {
            case .fail(let error): throw error
            case .image(let image): return image
            }
        }
    }

    private let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 32, height: 32),
        styleMask: [.titled],
        backing: .buffered,
        defer: true
    )
    private let internalError = NSError(domain: SCStreamErrorDomain, code: -3811)

    /// A 32 by 32 sRGB image, filled mid grey when composited, left transparent when blank.
    private func image(composited: Bool) throws -> CGImage {
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try #require(
            CGContext(
                data: nil,
                width: 32,
                height: 32,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
        )
        if composited {
            context.setFillColor(CGColor(srgbRed: 0.5, green: 0.5, blue: 0.5, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 32, height: 32))
        }
        return try #require(context.makeImage())
    }

    private func check(_ script: Script, onActiveSpace: Bool = true) async throws -> CGImage? {
        try await captureForCheck(window, onActiveSpace: { _ in onActiveSpace }, capture: script.capture)
    }

    @Test func internalErrorThenImageReturnsTheImage() async throws {
        let composited = try image(composited: true)
        let script = Script([.fail(internalError), .image(composited)])
        let result = try await check(script)
        #expect(result === composited)
        #expect(script.calls == 2)
    }

    @Test func internalErrorTwiceIsThrown() async throws {
        let script = Script([.fail(internalError), .fail(internalError)])
        let error = await #expect(throws: NSError.self) { try await check(script) }
        #expect(error?.domain == SCStreamErrorDomain)
        #expect(error?.code == -3811)
        #expect(script.calls == 2)
    }

    @Test func missingDisplayTwiceIsAKnownIssue() async throws {
        let missing = WindowSnapshot.SnapshotError.missingDisplay
        let script = Script([.fail(missing), .fail(missing)])
        let result = try await check(script)
        #expect(result == nil)
        #expect(script.calls == 2)
    }

    @Test func offTheActiveSpaceNeverCaptures() async throws {
        let script = Script([])
        let result = try await check(script, onActiveSpace: false)
        #expect(result == nil)
        #expect(script.calls == 0)
    }

    @Test func blankThenImageReturnsTheImage() async throws {
        let composited = try image(composited: true)
        let script = Script([.image(try image(composited: false)), .image(composited)])
        let result = try await check(script)
        #expect(result === composited)
        #expect(script.calls == 2)
    }

    @Test func blankTwiceOnTheActiveSpaceReturnsTheBlankImage() async throws {
        let blank = try image(composited: false)
        let script = Script([.image(try image(composited: false)), .image(blank)])
        let result = try await check(script)
        #expect(result === blank)
        #expect(script.calls == 2)
    }
}
