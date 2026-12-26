import AppKit
import SwiftUI
import Testing

@testable import HaloUI

/// What a person sees while the onboarding column changes: the new texts stand in their place from the first frame, and
/// no old text lies between them. Read from the pixels of every frame.
@Suite(.serialized) @MainActor struct OnboardingTransitionTests {
    enum Change: CaseIterable { case microphoneAllowed, nextStep, previousStep }

    @Test(arguments: Change.allCases) func nothingStandsWhereNothingStays(change: Change) async throws {
        let allowed = Self.microphone(.granted)
        let typing = OnboardingViewState(
            currentStep: .typing, numberedSteps: Self.steps, typingListName: "Accessibility", appName: "Halo",
            guideLines: ["Open System Settings.", "Turn on Halo."])
        let (before, after): (OnboardingViewState, OnboardingViewState) =
            switch change {
            case .microphoneAllowed: (Self.microphone(.notRequested), allowed)
            case .nextStep: (allowed, typing)
            case .previousStep: (typing, allowed)
            }
        let page = try Page(before)
        defer { page.window.close() }
        try await Task.sleep(for: .milliseconds(400))
        page.show(after)
        var frames: [Set<Int>] = []
        let start = ContinuousClock.now
        while ContinuousClock.now - start < .milliseconds(600) {
            try await Task.sleep(for: .milliseconds(8))
            frames.append(try page.inkedRows())
        }
        let final = try #require(frames.last)
        try #require(final.count > 60, "the step is drawn")
        // The new step rises by 4 pt as it fades in.
        let allowedRows = Set(final.flatMap { ($0 - 5)...($0 + 5) })
        let stray = frames.map { $0.subtracting(allowedRows).count }
        #expect(stray.allSatisfy { $0 == 0 }, "rows with stray text, frame by frame: \(stray)")
    }

    private static let steps: [OnboardingStep] = [.microphone, .typing, .tryIt, .shortcuts, .anywhere]

    private static func microphone(_ permission: PermissionPhase) -> OnboardingViewState {
        var state = OnboardingViewState(
            currentStep: .microphone, numberedSteps: steps, typingListName: "Accessibility", appName: "Halo",
            permission: permission, deviceName: permission == .granted ? "MacBook Pro Microphone" : nil,
            levelVerdict: permission == .granted ? .tooQuiet : nil)
        state.microphoneChoice = MicrophoneChoice(devices: [.init(id: "builtin", name: "Built-in Microphone")])
        return state
    }

    @MainActor private final class Page {
        private let host: NSHostingView<AnyView>
        let window: NSWindow

        init(_ state: OnboardingViewState) throws {
            let size = CGSize(width: HaloTokens.Onboarding.windowWidth, height: HaloTokens.Onboarding.windowHeight)
            host = NSHostingView(rootView: Self.view(state))
            host.appearance = NSAppearance(named: .aqua)
            window = NSWindow(
                contentRect: CGRect(origin: CGPoint(x: 80, y: 80), size: size), styleMask: [.borderless],
                backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            window.orderFrontRegardless()
            host.layoutSubtreeIfNeeded()
        }

        private static func view(_ state: OnboardingViewState) -> AnyView {
            AnyView(OnboardingView(state: state, actions: OnboardingActions()))
        }

        func show(_ state: OnboardingViewState) { host.rootView = Self.view(state) }

        /// The rows, in points, with anything but the ground in the text column, above the pinned buttons.
        func inkedRows() throws -> Set<Int> {
            let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: rep)
            let scale = rep.pixelsHigh / Int(host.bounds.height)
            let left = Int(HaloTokens.Onboarding.plateWidth + 30) * scale
            let ground = try #require(rep.colorAt(x: left, y: 20 * scale)?.usingColorSpace(.sRGB))
            var rows: Set<Int> = []
            for y in 0..<(Int(host.bounds.height) - 90) {
                for x in stride(from: left, to: left + 300 * scale, by: scale) {
                    guard let color = rep.colorAt(x: x, y: y * scale)?.usingColorSpace(.sRGB) else { continue }
                    if abs(color.brightnessComponent - ground.brightnessComponent) > 0.06 {
                        rows.insert(y)
                        break
                    }
                }
            }
            return rows
        }
    }
}
