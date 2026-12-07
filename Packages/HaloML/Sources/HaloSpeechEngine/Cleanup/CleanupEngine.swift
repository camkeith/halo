import CLlama
import Darwin
import Foundation
import HaloCore
import Synchronization

/// The speech service's cleanup model seam (add-dictation-cleanup D7): the responder asks it, tests use a fake.
public protocol CleanupModel: Sendable {
    func generate(_ request: CleanupModelRequest) async -> CleanupModelReply
}

/// The D7 model and context parameters for one Mac.
struct CleanupLoadParameters: Sendable, Equatable {
    var contextSize: Int
    var threads: Int
    /// Repacked weights (`use_extra_bufts`); off at 8 GiB, where they would cost about 0.3 GB more.
    var extraBufferTypes: Bool
}

/// A loaded cleanup model. The live one is `LlamaCleanupHost`; tests count loader calls with a fake.
protocol CleanupRunner: Sendable {
    /// `arrival` is when the request reached the service; its deadline and `modelMilliseconds` count from there.
    func generate(_ request: CleanupModelRequest, arrival: ContinuousClock.Instant) async -> CleanupModelReply
}

/// Loads the verified GGUF file with the given parameters.
typealias CleanupLoader = @Sendable (URL, CleanupLoadParameters) async throws -> any CleanupRunner

/// The s1-mini host in `HaloSpeech.xpc` (D7). It only runs the model: the route, the rule passes, the guard and the
/// fallback run in the app (D1). Nothing loads in `init`; `SpeechEngine` calls `load(root:)` after the Parakeet loads.
public actor CleanupEngine: CleanupModel {
    /// Bytes in one gibibyte; `hw.memsize` at or below 8 of them is the 8 GB tier.
    private static let gibibyte: UInt64 = 1024 * 1024 * 1024
    private static let verifyQueue = DispatchQueue(label: "io.github.camkeith.halo.speech.cleanup", qos: .utility)

    private(set) var state: SpeechEngineState = .notInstalled
    private var runner: (any CleanupRunner)?
    private let spec: ModelSpec
    private let loader: CleanupLoader
    private let parameters: CleanupLoadParameters

    public init() {
        self.init(spec: HaloCore.ModelRegistry.s1MiniQ4KM, loader: LlamaCleanupHost.load)
    }

    init(
        spec: ModelSpec, loader: @escaping CleanupLoader,
        parameters: CleanupLoadParameters = CleanupEngine.machineParameters()
    ) {
        self.spec = spec
        self.loader = loader
        self.parameters = parameters
    }

    /// Verifies the install under `root` and loads it: `notInstalled` when the GGUF file is absent, `failed` when
    /// verification or the load fails (no llama call after a failed verification), else `ready`. Returns the state.
    @discardableResult
    func load(root: URL) async -> SpeechEngineState {
        let directory = ModelStoreLocation.installDirectory(for: spec, root: root)
        guard let file = spec.files.first(where: { $0.path.hasSuffix(".gguf") }) else {
            state = .failed(description: "no gguf file in the registry entry")
            return state
        }
        let url = directory.appending(path: file.path, directoryHint: .notDirectory)
        guard FileManager.default.fileExists(atPath: url.path) else {
            state = .notInstalled
            return state
        }
        state = .loading
        let spec = spec
        do {
            // Hashing about 480 MB: keep it off the cooperative pool.
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                Self.verifyQueue.async {
                    continuation.resume(with: Result { try ModelVerifier.verify(spec, in: directory) })
                }
            }
        } catch {
            state = .failed(description: "verification failed: \(error)")
            return state
        }
        do {
            runner = try await loader(url, parameters)
            state = .ready
        } catch {
            state = .failed(description: "load failed: \(error)")
        }
        return state
    }

    public func generate(_ request: CleanupModelRequest) async -> CleanupModelReply {
        let arrival = ContinuousClock.now
        guard state == .ready, let runner else {
            return CleanupModelReply(text: nil, failure: .modelNotReady, modelMilliseconds: nil)
        }
        return await runner.generate(request, arrival: arrival)
    }

    // MARK: Pure parts

    /// The model card's system prompt (s1-mini at `88f6b158`).
    static let systemPrompt =
        "You are a text normalizer for speech-to-text transcripts. The input begins with a control line specifying "
        + "the styling, structure, and context settings; clean the transcript to match those settings and output "
        + "only the cleaned text."

    /// The chat template rendered by hand with thinking off (D7). The prefix is the same for every request.
    static func prompt(control: CleanupControl, text: String) -> (prefix: String, turn: String) {
        let prefix = "<|im_start|>system\n" + systemPrompt + "<|im_end|>\n<|im_start|>user\n"
        let turn =
            control.controlLine + "\n" + text + "<|im_end|>\n<|im_start|>assistant\n<think>\n\n</think>\n\n"
        return (prefix, turn)
    }

    /// Whether the prompt and the longest allowed output fit the context.
    static func fits(prefix: Int, turn: Int, maxTokens: Int, nCtx: Int) -> Bool {
        prefix + turn + maxTokens <= nCtx
    }

    /// 1.3 times the input plus 32 (model card best practice 3).
    static func maxTokens(inputTokens: Int) -> Int {
        Int((1.3 * Double(inputTokens)).rounded(.up)) + 32
    }

    /// D7: 8 threads with 8 or more performance cores, else at most 4; no repack and a 1,024-token context at 8 GiB.
    static func parameters(memoryBytes: UInt64, performanceCores: Int) -> CleanupLoadParameters {
        let small = memoryBytes <= 8 * gibibyte
        return CleanupLoadParameters(
            contextSize: small ? 1_024 : 2_048,
            threads: performanceCores >= 8 ? 8 : min(4, max(1, performanceCores)),
            extraBufferTypes: !small)
    }

    /// The parameters for this Mac, from `hw.memsize` and `hw.perflevel0.physicalcpu`.
    static func machineParameters() -> CleanupLoadParameters {
        var memory: UInt64 = 0
        var memorySize = MemoryLayout<UInt64>.size
        if sysctlbyname("hw.memsize", &memory, &memorySize, nil, 0) != 0 { memory = 8 * gibibyte }
        var cores: Int32 = 0
        var coresSize = MemoryLayout<Int32>.size
        if sysctlbyname("hw.perflevel0.physicalcpu", &cores, &coresSize, nil, 0) != 0 { cores = 4 }
        return parameters(memoryBytes: memory, performanceCores: Int(cores))
    }
}

/// One dedicated thread at `.userInitiated` that runs every llama call in order (D7): a 100 ms compute never blocks a
/// cooperative-pool thread, and ggml's per-graph workers are created from this thread, so they inherit its QoS.
final class LlamaThread: Sendable {
    private final class Queue: Sendable {
        let jobs = Mutex<[@Sendable () -> Void]>([])
        let stopped = Atomic<Bool>(false)
        let signal = DispatchSemaphore(value: 0)
    }

    private let queue = Queue()

    init() {
        let queue = queue
        let thread = Thread {
            while true {
                queue.signal.wait()
                if queue.stopped.load(ordering: .acquiring) { return }
                let job = queue.jobs.withLock { $0.isEmpty ? nil : $0.removeFirst() }
                job?()
            }
        }
        thread.name = "io.github.camkeith.halo.speech.cleanup"
        thread.qualityOfService = .userInitiated
        thread.start()
    }

    /// Ends the thread; no job can be pending, because each one holds a reference to its owner.
    deinit {
        queue.stopped.store(true, ordering: .releasing)
        queue.signal.signal()
    }

    /// Runs `work` on the thread after every job queued before it.
    func run<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            queue.jobs.withLock { $0.append { continuation.resume(returning: work()) } }
            queue.signal.signal()
        }
    }
}

/// The deadline the abort callback reads, in `DispatchTime` uptime nanoseconds; `UInt64.max` means none.
private final class LlamaDeadline: Sendable {
    let nanoseconds = Atomic<UInt64>(UInt64.max)

    var passed: Bool { DispatchTime.now().uptimeNanoseconds >= nanoseconds.load(ordering: .relaxed) }
}

/// s1-mini on llama.cpp, CPU only (D6, D7). Every pointer is touched only on `thread`, which is why the class may be
/// `@unchecked Sendable`.
final class LlamaCleanupHost: CleanupRunner, @unchecked Sendable {
    struct LoadError: Error, CustomStringConvertible {
        let description: String
    }

    private enum Step {
        case ok
        case aborted
        case failed
    }

    private let thread: LlamaThread
    private let deadline = LlamaDeadline()
    private let contextSize: Int
    private var model: OpaquePointer?
    private var context: OpaquePointer?
    private var sampler: UnsafeMutablePointer<llama_sampler>?
    private var vocab: OpaquePointer?
    private var prefixCount = 0
    /// The last request's generated tokens and the time spent decoding them one at a time, for the latency harness
    /// (R5). Numbers only; never logged.
    let lastGeneration = Mutex<(tokens: Int, nanoseconds: UInt64)>((0, 0))

    private init(thread: LlamaThread, contextSize: Int) {
        self.thread = thread
        self.contextSize = contextSize
    }

    deinit {
        if let sampler { llama_sampler_free(sampler) }
        if let context { llama_free(context) }
        if let model { llama_model_free(model) }
    }

    /// The live `CleanupLoader`: loads on a new `LlamaThread` and decodes the prompt prefix once.
    static let load: CleanupLoader = { url, parameters in
        LlamaRuntime.start()
        let thread = LlamaThread()
        let host = LlamaCleanupHost(thread: thread, contextSize: parameters.contextSize)
        let error = await thread.run { host.open(path: url.path, parameters: parameters) }
        if let error { throw LoadError(description: error) }
        return host
    }

    func generate(_ request: CleanupModelRequest, arrival: ContinuousClock.Instant) async -> CleanupModelReply {
        // Bounded to a minute, so a large value from XPC cannot overflow the nanosecond arithmetic.
        let milliseconds = min(max(0, request.deadlineMilliseconds), 60_000)
        let deadline = DispatchTime.now().uptimeNanoseconds + UInt64(milliseconds) * 1_000_000
        return await thread.run {
            let (text, failure) = self.run(request, deadline: deadline)
            let elapsed = Int((ContinuousClock.now - arrival) / .milliseconds(1))
            return CleanupModelReply(text: text, failure: failure, modelMilliseconds: text == nil ? nil : elapsed)
        }
    }

    // MARK: On the thread only

    /// Loads the model and context with the D7 parameters and decodes the prefix. Returns a description on failure.
    private func open(path: String, parameters: CleanupLoadParameters) -> String? {
        var modelParameters = llama_model_default_params()
        modelParameters.n_gpu_layers = 0
        modelParameters.load_mode = LLAMA_LOAD_MODE_MMAP
        modelParameters.use_extra_bufts = parameters.extraBufferTypes
        guard let model = llama_model_load_from_file(path, modelParameters) else { return "model load failed" }
        self.model = model

        var contextParameters = llama_context_default_params()
        contextParameters.n_ctx = UInt32(parameters.contextSize)
        contextParameters.n_batch = 512
        contextParameters.n_ubatch = 512
        contextParameters.n_threads = Int32(parameters.threads)
        contextParameters.n_threads_batch = Int32(parameters.threads)
        contextParameters.flash_attn_type = LLAMA_FLASH_ATTN_TYPE_DISABLED
        contextParameters.offload_kqv = false
        contextParameters.op_offload = false
        guard let context = llama_init_from_model(model, contextParameters) else { return "context init failed" }
        self.context = context
        llama_set_abort_callback(
            context,
            { data in
                guard let data else { return false }
                return Unmanaged<LlamaDeadline>.fromOpaque(data).takeUnretainedValue().passed
            }, Unmanaged.passUnretained(deadline).toOpaque())

        let vocab = llama_model_get_vocab(model)
        self.vocab = vocab
        let chain = llama_sampler_chain_init(llama_sampler_chain_default_params())
        llama_sampler_chain_add(chain, llama_sampler_init_greedy())
        sampler = chain

        let prefix = CleanupEngine.prompt(
            control: CleanupControl(style: .standard, lists: false, email: false), text: ""
        )
        .prefix
        guard let tokens = tokenize(prefix, special: true), !tokens.isEmpty else { return "prefix tokenize failed" }
        deadline.nanoseconds.store(UInt64.max, ordering: .relaxed)
        guard decode(tokens, from: 0) == .ok else { return "prefix decode failed" }
        prefixCount = tokens.count
        return nil
    }

    /// One request: trim to the prefix, check the budget, decode the turn, then generate greedily.
    private func run(_ request: CleanupModelRequest, deadline: UInt64) -> (String?, CleanupModelFailure?) {
        guard let context, let sampler, let vocab else { return (nil, .modelNotReady) }
        self.deadline.nanoseconds.store(deadline, ordering: .relaxed)
        defer { self.deadline.nanoseconds.store(UInt64.max, ordering: .relaxed) }
        if self.deadline.passed { return (nil, .deadline) }

        guard llama_memory_seq_rm(llama_get_memory(context), 0, llama_pos(prefixCount), -1) else {
            return (nil, .modelFailed)
        }
        let turn = CleanupEngine.prompt(control: request.control, text: request.text).turn
        guard let turnTokens = tokenize(turn, special: true), let input = tokenize(request.text, special: false)
        else { return (nil, .modelFailed) }
        let maxTokens = CleanupEngine.maxTokens(inputTokens: input.count)
        guard
            CleanupEngine.fits(
                prefix: prefixCount, turn: turnTokens.count, maxTokens: maxTokens, nCtx: contextSize)
        else { return (nil, .tooLong) }

        llama_sampler_reset(sampler)
        var position = prefixCount
        switch decode(turnTokens, from: position) {
        case .ok: position += turnTokens.count
        case .aborted: return (nil, .deadline)
        case .failed: return (nil, .modelFailed)
        }
        var bytes: [UInt8] = []
        var generated = 0
        var decodeNanoseconds: UInt64 = 0
        for _ in 0..<maxTokens {
            let token = llama_sampler_sample(sampler, context, -1)
            if llama_vocab_is_eog(vocab, token) { break }
            bytes += piece(token)
            if self.deadline.passed { return (nil, .deadline) }
            let decodeStart = DispatchTime.now().uptimeNanoseconds
            switch decode([token], from: position) {
            case .ok: position += 1
            case .aborted: return (nil, .deadline)
            case .failed: return (nil, .modelFailed)
            }
            decodeNanoseconds += DispatchTime.now().uptimeNanoseconds - decodeStart
            generated += 1
        }
        lastGeneration.withLock { $0 = (generated, decodeNanoseconds) }
        let text = String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return (text, nil)
    }

    /// Decodes `tokens` at consecutive positions from `start` with the extended batch API, in batches of at most
    /// `n_batch`, with logits on each batch's last token.
    private func decode(_ tokens: [llama_token], from start: Int) -> Step {
        guard let context, let batch = llama_batch_ext_init(context) else { return .failed }
        defer { llama_batch_ext_free(batch) }
        let size = Int(llama_n_batch(context))
        var position = start
        for chunkStart in stride(from: 0, to: tokens.count, by: size) {
            llama_batch_ext_clear(batch)
            var last: Int32 = -1
            for token in tokens[chunkStart..<min(chunkStart + size, tokens.count)] {
                let index = llama_batch_ext_add_token(batch, 0, token)
                guard index >= 0 else { return .failed }
                var pos = llama_pos(position)
                guard llama_batch_ext_set_pos(batch, index, &pos) else { return .failed }
                position += 1
                last = index
            }
            guard llama_batch_ext_set_output_logits(batch, last, true) else { return .failed }
            switch llama_process(context, LLAMA_PROCESS_TYPE_DECODE, batch) {
            case 0: continue
            case 2: return .aborted
            default: return .failed
            }
        }
        return .ok
    }

    private func tokenize(_ text: String, special: Bool) -> [llama_token]? {
        guard let vocab else { return nil }
        let utf8 = Array(text.utf8CString)
        let length = Int32(utf8.count - 1)
        var tokens = [llama_token](repeating: 0, count: utf8.count + 8)
        var count = llama_tokenize(vocab, utf8, length, &tokens, Int32(tokens.count), false, special)
        if count < 0, count != Int32.min {
            tokens = [llama_token](repeating: 0, count: Int(-count))
            count = llama_tokenize(vocab, utf8, length, &tokens, Int32(tokens.count), false, special)
        }
        guard count >= 0 else { return nil }
        return Array(tokens.prefix(Int(count)))
    }

    private func piece(_ token: llama_token) -> [UInt8] {
        var buffer = [CChar](repeating: 0, count: 64)
        var count = llama_token_to_piece(vocab, token, &buffer, Int32(buffer.count), 0, false)
        if count < 0 {
            buffer = [CChar](repeating: 0, count: Int(-count))
            count = llama_token_to_piece(vocab, token, &buffer, Int32(buffer.count), 0, false)
        }
        return buffer.prefix(max(0, Int(count))).map { UInt8(bitPattern: $0) }
    }
}
