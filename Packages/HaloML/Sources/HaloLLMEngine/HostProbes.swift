import Darwin
import Foundation
import HaloCore
import IOKit.ps
import MLX
import Metal
import XPC

/// Free plus inactive pages from `host_statistics64(HOST_VM_INFO64)`, `hw.memsize` and Metal's working set (D5, D6).
public struct HostMemoryProbe: MemoryProbe {
    public let memoryBytes: UInt64 = ProcessInfo.processInfo.physicalMemory
    public let workingSetBytes: UInt64 = MTLCreateSystemDefaultDevice()?.recommendedMaxWorkingSetSize ?? 0

    public init() {}

    public func freeBytes() -> Int64 {
        var info = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return 0 }
        return (Int64(info.free_count) + Int64(info.inactive_count)) * Int64(getpagesize())
    }
}

/// Holds an XPC transaction while a model is resident or a job is queued, so launchd never idle-exits the service
/// with a model in memory and may idle-exit it after an unload (D6).
public struct XPCTransactionHook: TransactionHook {
    public init() {}
    public func begin() { xpc_transaction_begin() }
    public func end() { xpc_transaction_end() }
}

extension MachineInfo {
    /// This Mac: `machdep.cpu.brand_string`, memory in GB, the power source and Low Power Mode.
    public static func current() -> MachineInfo {
        var size = 0
        sysctlbyname("machdep.cpu.brand_string", nil, &size, nil, 0)
        var chars = [CChar](repeating: 0, count: max(size, 1))
        sysctlbyname("machdep.cpu.brand_string", &chars, &size, nil, 0)
        let chip = String(decoding: chars.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        return MachineInfo(
            chip: chip, memoryGB: Int(ProcessInfo.processInfo.physicalMemory / HardwareModelTiers.gibibyte),
            onCharger: {
                guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
                    let source = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue()
                else { return true }
                return (source as String) == kIOPMACPowerKey
            }, lowPower: { ProcessInfo.processInfo.isLowPowerModeEnabled })
    }
}

extension MLXMemoryHooks {
    /// MLX's allocator. Mapped lookup tables count as MLX memory but not as Halo's.
    public static let mlx = MLXMemoryHooks(
        clearCache: { Memory.clearCache() }, resetPeak: { Memory.peakMemory = 0 },
        peakBytes: { Int64(Memory.peakMemory - MappedRows.mappedBytes.load(ordering: .relaxed)) })
}

extension ModelManager {
    /// The service's manager over `Environment.production`.
    public static func production(
        gate: GPUGate, defaults: UserDefaults = .standard, root: URL = ModelStoreLocation.defaultRoot()
    ) -> ModelManager {
        ModelManager(environment: .production(gate: gate, defaults: defaults, root: root))
    }
}

extension ModelManager.Environment {
    /// Halo's store (or `root`, for the gate runner), the real memory and power probes, MLX's allocator and the
    /// service's own defaults.
    static func production(gate: GPUGate, defaults: UserDefaults, root: URL) -> Self {
        let flag = gate.flag
        return Self(
            loader: MLXModelLoader(gate: flag), verifier: ServiceVerifier(root: root, shouldPause: { flag.isHeld }),
            memory: HostMemoryProbe(), transaction: XPCTransactionHook(), gate: gate, mlx: .mlx,
            machine: .current(), defaults: ServiceDefaults(defaults))
    }
}
