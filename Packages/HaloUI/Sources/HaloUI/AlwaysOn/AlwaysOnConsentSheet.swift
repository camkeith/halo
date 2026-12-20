import HaloCore
import SwiftUI

/// What the consent sheet shows (add-always-on D10, task 5.3): the versioned text with the kept windows and the
/// chord filled in, and, when the voice detector is missing, the line that says the button downloads it first (D7).
/// The app supplies the text and the detector's state and does the work; the sheet only reports Cancel or Turn On.
public struct AlwaysOnConsentState: Equatable, Sendable {
    /// The voice detector Always-on needs (Silero, `ModelRegistry.meetings`).
    public enum Detector: Equatable, Sendable {
        case installed
        /// Turn On downloads it, then turns on.
        case missing
        /// The download runs; `fraction` is nil before the size is known.
        case downloading(fraction: Double?)
        /// The last download failed; Turn On tries again.
        case failed
        /// Halo is Offline, so nothing can download and Turn On is unavailable.
        case offline
    }

    public static let downloadLine = "Downloads the voice detector (1 MB) from huggingface.co."
    public static let downloadingLine = "Downloading the voice detector…"
    public static let failedLine = "The voice detector didn't download. Turn On tries again."

    public var text: AlwaysOnConsentText
    public var detector: Detector

    public init(text: AlwaysOnConsentText, detector: Detector) {
        self.text = text
        self.detector = detector
    }

    /// The line under the text, nil when the detector is installed.
    public var detectorLine: String? {
        switch detector {
        case .installed: nil
        case .missing: Self.downloadLine
        case .downloading: Self.downloadingLine
        case .failed: Self.failedLine
        case .offline: ModelDownloadCopy.offlineLine
        }
    }

    /// Turn On can be pressed: not while the detector downloads, nor while Halo is Offline without it.
    public var canAccept: Bool {
        switch detector {
        case .installed, .missing, .failed: true
        case .downloading, .offline: false
        }
    }

    /// The download's progress for the bar, nil when no download runs or its size is not known yet.
    public var progress: Double? {
        if case .downloading(let fraction) = detector { fraction } else { nil }
    }
}

/// The consent sheet. Cancel answers Escape; Turn On has no Return default, so a stray key never starts recording.
public struct AlwaysOnConsentSheet: View {
    private let state: AlwaysOnConsentState
    private let cancel: @MainActor () -> Void
    private let accept: @MainActor () -> Void

    public init(
        state: AlwaysOnConsentState, cancel: @escaping @MainActor () -> Void,
        accept: @escaping @MainActor () -> Void
    ) {
        self.state = state
        self.cancel = cancel
        self.accept = accept
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: HaloTokens.Spacing.lg) {
            Text(verbatim: AlwaysOnConsentText.title)
                .haloTextStyle(HaloTokens.Typography.headline)
                .foregroundStyle(HaloTokens.Color.ink.color)
                .accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading, spacing: HaloTokens.Spacing.md) {
                ForEach(Array(state.text.paragraphs.enumerated()), id: \.offset) { _, line in
                    paragraph(line, color: HaloTokens.Color.ink)
                }
            }
            if let line = state.detectorLine {
                VStack(alignment: .leading, spacing: HaloTokens.Spacing.xs) {
                    paragraph(line, color: HaloTokens.Color.ink2)
                    if case .downloading = state.detector {
                        ProgressView(value: state.progress)
                            .progressViewStyle(.linear)
                            .accessibilityLabel(AlwaysOnConsentState.downloadingLine)
                    }
                }
            }
            HStack(spacing: HaloTokens.Spacing.sm) {
                Spacer()
                Button(AlwaysOnConsentText.cancelButton, role: .cancel, action: cancel)
                    .keyboardShortcut(.cancelAction)
                    .buttonStyle(HaloButtonStyle(.secondary))
                // No default action: Return alone must not start recording.
                Button(AlwaysOnConsentText.acceptButton, action: accept)
                    .buttonStyle(HaloButtonStyle(.primary))
                    .disabled(!state.canAccept)
            }
        }
        .padding(HaloTokens.Spacing.xl2)
        .frame(width: 520)
        .background(HaloTokens.Color.ground.color, ignoresSafeAreaEdges: .all)
    }

    private func paragraph(_ line: String, color: ColorToken) -> some View {
        Text(verbatim: line)
            .haloTextStyle(HaloTokens.Typography.body)
            .foregroundStyle(color.color)
            .fixedSize(horizontal: false, vertical: true)
    }
}
