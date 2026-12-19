import AppKit
import SwiftUI
import Testing

@testable import HaloUI

/// The plate's live mark is one VoiceOver element labelled "Halo" with the state as its value, and the glossy
/// still is hidden (onboarding-live-mark D11). Hosted for real, because a label applied the wrong way around the
/// hidden mark views would be dropped without a compile error.
/// The tree walk temporarily sets AppKit's private process-wide `accessibilityEnabled` and
/// `setAccessibilityEnhancedUserInterface:` flags and restores them synchronously before returning.
@Suite(.serialized) @MainActor struct PlateAccessibilityTests {
    private func state(
        _ step: OnboardingStep, _ build: (inout OnboardingViewState) -> Void = { _ in }
    ) -> OnboardingViewState {
        var state = OnboardingViewState(
            currentStep: step, numberedSteps: [.microphone, .typing, .tryIt], typingListName: "Accessibility",
            appName: "Halo")
        build(&state)
        return state
    }

    private func tryIt(_ phase: TryPhase) -> OnboardingViewState {
        state(.tryIt) { $0.tryPhase = phase }
    }

    private func host(_ state: OnboardingViewState) -> (NSWindow, NSHostingView<PlateView>) {
        let hosting = NSHostingView(rootView: PlateView(state: state, actions: OnboardingActions()))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 640), styleMask: [.titled], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        return (window, hosting)
    }

    private func elements(_ state: OnboardingViewState) -> [(label: String, value: String?)] {
        let (window, hosting) = host(state)
        defer { window.close() }
        return elements(in: hosting)
    }

    /// Every labelled element in the hosted plate, with its value. SwiftUI builds its accessibility nodes only
    /// once AppKit believes an assistive client is attached, so the test sets the application's flags the way a
    /// client's first request does.
    private func elements(in hosting: NSHostingView<PlateView>) -> [(label: String, value: String?)] {
        let app = NSApplication.shared
        app.setValue(true, forKey: "accessibilityEnabled")
        app.perform(NSSelectorFromString("setAccessibilityEnhancedUserInterface:"), with: NSNumber(value: true))
        // The flags are process-wide: put them back so later suites run without an assistive client.
        defer {
            app.perform(NSSelectorFromString("setAccessibilityEnhancedUserInterface:"), with: NSNumber(value: false))
            app.setValue(false, forKey: "accessibilityEnabled")
        }
        hosting.frame = NSRect(x: 0, y: 0, width: 320, height: 640)
        hosting.layoutSubtreeIfNeeded()
        var found: [(label: String, value: String?)] = []
        walk(hosting, depth: 0) { element in
            guard let label = Self.attribute(element, "accessibilityLabel") as? String, !label.isEmpty else { return }
            // A SwiftUI element without a native value reports the string as its value description.
            let value =
                Self.attribute(element, "accessibilityValue")
                ?? Self.attribute(element, "accessibilityValueDescription")
            found.append((label, value as? String))
        }
        return found
    }

    /// The values of the elements labelled "Halo".
    private func haloElements(_ state: OnboardingViewState) -> [String?] {
        let (window, hosting) = host(state)
        defer { window.close() }
        return haloElements(in: hosting)
    }

    private func haloElements(in hosting: NSHostingView<PlateView>) -> [String?] {
        elements(in: hosting).filter { $0.label == "Halo" }.map(\.value)
    }

    /// Walks the tree through Objective-C dispatch, because SwiftUI's nodes answer the accessibility methods without
    /// declaring the `NSAccessibility` protocol.
    private func walk(_ element: NSObject, depth: Int, visit: (NSObject) -> Void) {
        visit(element)
        guard depth < 40 else { return }
        for case let child as NSObject in Self.attribute(element, "accessibilityChildren") as? [Any] ?? [] {
            walk(child, depth: depth + 1, visit: visit)
        }
    }

    private static func attribute(_ element: NSObject, _ name: String) -> Any? {
        let selector = NSSelectorFromString(name)
        guard element.responds(to: selector) else { return nil }
        return element.perform(selector)?.takeUnretainedValue()
    }

    @Test func listeningIsOneElement() {
        #expect(haloElements(tryIt(.listening(level: -20, elapsed: 1, handsFree: false))) == ["Listening"])
    }

    @Test func resultIsDone() {
        #expect(haloElements(tryIt(.result(text: "Hello", hallmark: "h", caption: nil))) == ["Done"])
    }

    @Test func failedAttemptHasNoValue() {
        #expect(haloElements(tryIt(.message(TryPhase.tooShortMessage))) == [nil])
    }

    @Test func writingHasWritingValue() async throws {
        let (window, hosting) = host(tryIt(.writing))
        defer { window.close() }
        // Let the real plate complete its writing hold rather than assume the task wakes on time.
        let deadline = ContinuousClock.now + waitLimit(.seconds(5))
        var values = haloElements(in: hosting)
        while values != ["Writing"], ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
            values = haloElements(in: hosting)
        }
        #expect(values == ["Writing"])
    }

    @Test func microphoneCarriesTheVerdict() {
        let microphone = state(.microphone) {
            $0.permission = .granted
            $0.microphonePhase = .heard
            $0.deviceName = "Built-in Microphone"
            $0.levelVerdict = .tooLoud
        }
        #expect(haloElements(microphone) == ["Listening, too loud"])
    }

    @Test func glossyStillIsHidden() {
        for state in [tryIt(.ready), state(.welcome)] {
            let found = elements(state)
            // The tree is built (the step index is in it), and no element is the mark.
            #expect(!found.isEmpty)
            #expect(!found.contains { $0.label == "Halo" })
        }
    }
}
