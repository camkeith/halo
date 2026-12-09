import Darwin
import Foundation
import MLX
import Synchronization
import Testing

/// The Metal no-copy spike (add-llm-service D7, K2, task 5.2). Opt-in only, because it evaluates on the GPU:
/// `TEST_RUNNER_HALO_GPU_TESTS=1 make test`. Each tensor lives in a 16 KiB-aligned `vm_allocate` buffer rounded up
/// to 16 KiB; MLX wraps it without a copy when Metal accepts the exact byte count, and otherwise copies it and runs
/// the finalizer while the array is built. The test prints one line per length for design.md.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["HALO_GPU_TESTS"] == "1"), .serialized)
struct NoCopyBufferTests {
    struct Outcome: CustomStringConvertible {
        var bytes: Int
        var copied: Bool
        var activeDelta: Int
        var description: String {
            "NoCopyBufferTests: bytes=\(bytes) copied=\(copied) activeMemoryDelta=\(activeDelta)"
        }
    }

    struct AllocationFailed: Error {}

    final class Flag: Sendable {
        private let value = Atomic<Bool>(false)
        func set() { value.store(true, ordering: .sequentiallyConsistent) }
        var isSet: Bool { value.load(ordering: .sequentiallyConsistent) }
    }

    /// Wraps `count` elements of `dtype` (all ones) and sums them on the GPU.
    static func wrap(count: Int, dtype: DType, elementBytes: Int) throws -> Outcome {
        let bytes = count * elementBytes
        let rounded = (bytes + 16_383) / 16_384 * 16_384
        var address: vm_address_t = 0
        guard vm_allocate(mach_task_self_, &address, vm_size_t(rounded), VM_FLAGS_ANYWHERE) == KERN_SUCCESS else {
            throw AllocationFailed()
        }
        let pointer = UnsafeMutableRawPointer(bitPattern: UInt(address))!
        switch dtype {
        case .float32: pointer.initializeMemory(as: Float.self, repeating: 1, count: count)
        default: pointer.initializeMemory(as: UInt16.self, repeating: 0x3C00, count: count)  // float16 1.0
        }
        let finalized = Flag()
        return try withError {
            Device.withDefaultDevice(.gpu) {
                let before = Memory.activeMemory
                var array: MLXArray? = MLXArray(rawPointer: pointer, [count], dtype: dtype) {
                    vm_deallocate(mach_task_self_, address, vm_size_t(rounded))
                    finalized.set()
                }
                let copied = finalized.isSet
                let delta = Memory.activeMemory - before
                let sum = array!.asType(.float32, stream: .gpu).sum(stream: .gpu).item(Float.self)
                #expect(sum == Float(count))
                array = nil
                // The GPU's completion handler can hold the buffer briefly after `item`.
                let deadline = Date.now.addingTimeInterval(2)
                while !finalized.isSet, Date.now < deadline { usleep(1_000) }
                #expect(finalized.isSet)
                return Outcome(bytes: bytes, copied: copied, activeDelta: delta)
            }
        }
    }

    @Test func pageMultipleTensorIsNotCopied() throws {
        let outcome = try Self.wrap(count: 1_048_576, dtype: .float32, elementBytes: 4)
        print(outcome)
        #expect(!outcome.copied)
    }

    @Test func oddLengthTensorEvaluates() throws {
        // 4 MiB + 6 bytes: 2,097,155 float16 elements.
        print(try Self.wrap(count: 2_097_155, dtype: .float16, elementBytes: 2))
    }

    @Test func smallTensorEvaluates() throws {
        print(try Self.wrap(count: 512, dtype: .float32, elementBytes: 4))
    }
}
