import Foundation
import HaloCore
import HaloLLMEngine

// The language model service (add-llm-service D3, D10): MLX's cache limit for this Mac, the memory-pressure ladder,
// the dictation gate and the model manager behind the typed interface.
MemoryPolicy.apply(memoryBytes: ProcessInfo.processInfo.physicalMemory)

#if DEBUG
    // `make catalog` runs this executable headless as Halo's gate runner (D15); Release builds have no such branch.
    if CommandLine.arguments.contains("-HaloGateCatalog") {
        GateRunner.start(CommandLine.arguments)
    }
#endif

let gate = GPUGate()
let manager = ModelManager.production(gate: gate)
let monitor = MemoryPressureMonitor { level in Task { await manager.handlePressure(level) } }

withExtendedLifetime(monitor) {
    ServiceHost.run(
        kind: .llm, interface: { NSXPCInterface(with: HaloLLMServiceXPC.self) },
        makeRemoteInterface: { NSXPCInterface(with: HaloLLMStreamSinkXPC.self) },
        makeResponder: { LLMServiceResponder(ping: $0, manager: manager, gate: gate) })
}
