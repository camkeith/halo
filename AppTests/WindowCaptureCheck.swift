import AppKit
import Testing

@testable import Halo

/// The window as the snapshot command captures it, for a pixel check, retried once after an error or a blank image.
/// Nil (with a known issue recorded) when the window is off the active Space, or when the display is still missing
/// after the retry; any other capture error after the retry is thrown, and a second blank image is returned, so both
/// fail the test. Never used to excuse a pixel mismatch (fix-test-stability D6).
@MainActor func captureForCheck(
    _ window: NSWindow,
    onActiveSpace: @MainActor (NSWindow) -> Bool = { $0.isOnActiveSpace },
    capture: @MainActor (NSWindow) async throws -> CGImage = { try await WindowSnapshot.capture($0) }
) async throws -> CGImage? {
    let offSpace = "the window is not on the active Space"
    guard onActiveSpace(window) else {
        recordCaptureKnownIssue(offSpace)
        return nil
    }
    if let image = try? await capture(window), !isBlank(image) { return image }
    try await Task.sleep(for: .milliseconds(500))
    let retried: CGImage
    do {
        retried = try await capture(window)
    } catch {
        let missingDisplay = (error as? WindowSnapshot.SnapshotError) == .missingDisplay
        guard !onActiveSpace(window) || missingDisplay else { throw error }
        recordCaptureKnownIssue(WindowSnapshot.describe(error))
        return nil
    }
    if isBlank(retried) && !onActiveSpace(window) {
        recordCaptureKnownIssue(offSpace)
        return nil
    }
    return retried
}

private func recordCaptureKnownIssue(_ reason: String) {
    withKnownIssue(Comment(rawValue: reason), isIntermittent: true) {
        Issue.record(Comment(rawValue: reason))
    }
}

/// Every pixel of an evenly spaced 16 by 16 grid is transparent or black: the window was not composited.
private func isBlank(_ image: CGImage) -> Bool {
    let bitmap = NSBitmapImageRep(cgImage: image)
    for row in 0..<16 {
        for column in 0..<16 {
            let x = (2 * column + 1) * bitmap.pixelsWide / 32
            let y = (2 * row + 1) * bitmap.pixelsHigh / 32
            guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
            let rgb = [color.redComponent, color.greenComponent, color.blueComponent].map { Int(($0 * 255).rounded()) }
            if color.alphaComponent > 0 && rgb != [0, 0, 0] { return false }
        }
    }
    return true
}
