import AVFoundation
import Foundation
import Synchronization

/// Meter state the sink receiver updates. The receiver block only signals on the closed-to-open edge.
public final class MeterSinkState: Sendable {
    private let meter = Mutex(CaptureMeter())

    public init() {}

    public func consume(samples: UnsafeBufferPointer<Float>, duration: Double, wake: MeterLinkWake) {
        let opened = meter.withLock { meter -> Bool in
            meter.process(samples: samples, durationSeconds: duration).gateOpened
        }
        if opened { wake.signal() }
    }
}

/// `AVAudioSinkNode` receiver created in a nonisolated function (design.md 12.3).
///
/// Swift 6 must not isolate this block to the main actor: the audio thread would trap on that check.
/// `deliver` runs the same consume path the block uses, so tests can feed
/// synthetic samples without opening the microphone.
public final class MeterSinkReceiver: Sendable {
    private let receive:
        @Sendable (
            UnsafePointer<AudioTimeStamp>, AVAudioFrameCount, UnsafePointer<AudioBufferList>
        ) -> OSStatus

    public nonisolated static func make(
        wake: MeterLinkWake, state: MeterSinkState = MeterSinkState()
    ) -> MeterSinkReceiver {
        MeterSinkReceiver(wake: wake, state: state)
    }

    private nonisolated init(wake: MeterLinkWake, state: MeterSinkState) {
        let receive = Self.block(state: state, wake: wake)
        self.receive = receive
        // The node is not retained: it is not Sendable, and tests must not open the microphone.
        // Building it here checks that the block is a real sink receiver.
        _ = AVAudioSinkNode(receiverBlock: receive)
    }

    /// The block is formed in this nonisolated function, not in a main-actor method.
    private nonisolated static func block(
        state: MeterSinkState, wake: MeterLinkWake
    ) -> @Sendable (UnsafePointer<AudioTimeStamp>, AVAudioFrameCount, UnsafePointer<AudioBufferList>) -> OSStatus {
        { _, frameCount, list in
            guard frameCount > 0, let data = list.pointee.mBuffers.mData else { return noErr }
            let count = Int(frameCount)
            let samples = UnsafeBufferPointer(start: data.assumingMemoryBound(to: Float.self), count: count)
            state.consume(samples: samples, duration: Double(count) / 48_000, wake: wake)
            return noErr
        }
    }

    /// Feeds synthetic mono samples through the receiver block. Does not open the microphone.
    public func deliver(_ samples: [Float]) {
        guard !samples.isEmpty else { return }
        samples.withUnsafeBufferPointer { pointer in
            guard let base = pointer.baseAddress else { return }
            let bytes = UInt32(pointer.count * MemoryLayout<Float>.stride)
            let audio = AudioBuffer(
                mNumberChannels: 1, mDataByteSize: bytes, mData: UnsafeMutableRawPointer(mutating: base))
            var list = AudioBufferList(mNumberBuffers: 1, mBuffers: audio)
            var stamp = AudioTimeStamp()
            withUnsafePointer(to: &stamp) { stampPointer in
                withUnsafePointer(to: &list) { listPointer in
                    _ = receive(stampPointer, UInt32(pointer.count), listPointer)
                }
            }
        }
    }
}
