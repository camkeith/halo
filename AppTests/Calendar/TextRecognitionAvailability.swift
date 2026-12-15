import CoreGraphics
import Vision

/// Why Vision's text recognition cannot load on this Mac (a virtual Mac without the Neural Engine, such as the hosted
/// Xcode 27 canary), or nil when it runs. An OCR check records a known issue only for this reason, as
/// `AskAttachmentReaderTests` does.
func calendarTextRecognitionUnavailable(_ image: CGImage) async -> String? {
    var request = RecognizeTextRequest()
    request.recognitionLevel = .accurate
    do {
        _ = try await request.perform(on: image)
        return nil
    } catch {
        return "Vision text recognition cannot load on this Mac: \(error)"
    }
}
