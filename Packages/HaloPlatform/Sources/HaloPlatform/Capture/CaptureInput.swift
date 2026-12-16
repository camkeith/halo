import AVFoundation
import CoreAudio
import Darwin

/// The input's hardware format: what the staging ring and the 16 kHz converter are built for.
struct CaptureFormat: Equatable, Sendable {
    var sampleRate: Double
    var channelCount: Int
}

/// Why an input asks the hub to rebuild it (add-capture-hub D9).
enum CaptureInputChange: Equatable, Sendable {
    /// The device or its format changed (`AVAudioEngineConfigurationChange`, not the one pinning posts).
    case configuration
    /// `coreaudiod` restarted (`kAudioHardwarePropertyServiceRestarted`).
    case serviceRestarted
}

/// The realtime receiver an input calls once per IO cycle, on the audio thread: the
/// `AVAudioSinkNode` receiver block shape.
typealias CaptureReceiver =
    @Sendable (UnsafePointer<AudioTimeStamp>, AVAudioFrameCount, UnsafePointer<AudioBufferList>) -> OSStatus

/// The hub's microphone seam (add-capture-hub D2): `EngineInput` is the live one, tests use a
/// synthetic input that never touches CoreAudio (D15).
///
/// The hub calls `build`, then `start` and `stop` as demand comes and goes, and `tearDown` before a
/// rebuild or when it stops for good. After `stop` returns the receiver is not called again until
/// the next `start`.
protocol CaptureInput: AnyObject, Sendable {
    /// Called when the input must be rebuilt. The input never calls it for a change it caused itself.
    var onConfigurationChange: (@Sendable (CaptureInputChange) -> Void)? { get set }
    /// Builds the input on `deviceID` (nil follows the system default input) with the receiver that
    /// `receiver` makes for the input's format attached, prepared and not running. `receiver` is called
    /// once, after the format is read and validated, so the hub can size its staging ring for it. Throws
    /// `MicrophoneCaptureError.noInputDevice` when there is no usable input.
    func build(deviceID: AudioObjectID?, receiver: (CaptureFormat) -> CaptureReceiver) throws -> CaptureFormat
    /// Starts the input; the receiver is called once per IO cycle from then on.
    func start() throws
    /// Stops the input and leaves it prepared, so the microphone indicator goes off.
    func stop()
    /// Stops the input and releases everything `build` made.
    func tearDown()
}

extension StagingRing {
    /// The realtime receiver for `ring` (D3). Formed in a nonisolated static function so Swift never
    /// inserts an actor check on the audio thread (the `MeterSinkReceiver` pattern). Per call it mixes
    /// the cycle into the ring and signals `semaphore`, a value captured once: no lock, no allocation,
    /// no Objective-C, no logging. A cycle that does not fit is dropped and counted by the ring; the
    /// drain is woken either way.
    nonisolated static func receiver(writingInto ring: StagingRing, signalling semaphore: semaphore_t)
        -> CaptureReceiver
    {
        { timeStamp, frameCount, channels in
            guard frameCount > 0 else { return noErr }
            let stamp = timeStamp.pointee
            let hostTime =
                stamp.mFlags.contains(.hostTimeValid) ? stamp.mHostTime : mach_absolute_time()
            ring.write(channels: channels, frameCount: Int(frameCount), hostTime: hostTime)
            semaphore_signal(semaphore)
            return noErr
        }
    }
}
