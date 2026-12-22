import Foundation
import HaloCore
import HaloLLMEngine

#if HALO_DISTRIBUTION
    guard let policy = PeerSigningPolicy.distribution() else { fatalError("peer configuration invalid") }
    let peerSigning = policy
#else
    let peerSigning: PeerSigningPolicy? = nil
#endif

// The language model service (add-llm-service D3, D10): MLX's cache limit for this Mac, the memory-pressure ladder,
// the dictation gate and the model manager behind the typed interface.
MemoryPolicy.apply(memoryBytes: ProcessInfo.processInfo.physicalMemory)

#if DEBUG
    // `make catalog` runs this executable headless as Halo's gate runner (D15), and `make llm-latency` as its latency
    // bench; Release builds have no such branch.
    if CommandLine.arguments.contains(where: { $0 == "-HaloGateCatalog" || $0 == "-HaloGateLatency" }) {
        GateRunner.start(CommandLine.arguments)
    }
#endif

let gate = GPUGate()
let manager = ModelManager.production(gate: gate)
let monitor = MemoryPressureMonitor { level in Task { await manager.handlePressure(level) } }

withExtendedLifetime(monitor) {
    ServiceHost.run(
        kind: .llm, peerSigning: peerSigning, interface: { NSXPCInterface(with: HaloLLMServiceXPC.self) },
        makeRemoteInterface: { NSXPCInterface(with: HaloLLMStreamSinkXPC.self) },
        makeResponderFactory: { ping in { LLMServiceResponder(ping: ping, manager: manager, gate: gate) } })
}
