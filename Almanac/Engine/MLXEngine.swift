import Foundation
import MLX
import MLXLLM
import MLXLMCommon
import MLXVLM
import os

/// MLX-backed engine. Loads a local model directory downloaded by Almanac and streams
/// answers through the model's own chat template (reasoning and tool calls are parsed by
/// mlx-swift-lm).
///
/// Every prompt starts with the same system prompt and tool schemas, so their KV cache is
/// prefilled once and copied for each question (`PromptCache`); a tool round continues the
/// cache of the pass that asked for it, so only the results are prefilled.
///
/// Photos: the catalog's models carry their vision tower in the same files. A text-only
/// conversation runs on the text load (`LLMModelFactory`, no vision weights) exactly as before;
/// a conversation with a photo swaps to the vision load (`VLMModelFactory`) of the same folder,
/// unloading the text one first, and prefills its whole prompt with no cache reuse. It stays on
/// the vision load while the photo is in the conversation and swaps back on the next text-only
/// question (`EngineLoadPlan`). The vision model keeps its M-RoPE position offset in
/// `LMOutput.State`, outside the KV cache, so `PromptCache` snapshots aren't reused with it; see
/// "Photos and the prompt cache" in docs/MAINTAINING.md.
final class MLXEngine: InferenceEngine, @unchecked Sendable {
    private(set) var isReady: Bool = false
    private(set) var modelName: String?

    /// Instant beats clever: answers start streaming right away instead of after a long
    /// hidden reasoning pass. Reasoning still renders if a model emits it.
    var enableThinking = false
    /// Set before `load`, from the catalog: the model reads photos out of the box.
    var allowsVision = false

    private var container: ModelContainer?
    /// Which load `container` is, or was before memory pressure unloaded it.
    private var kind: EngineContainerKind = .text
    private var plan = EngineLoadPlan()
    private var imageSpec = ImageInputSpec()
    /// Whether snapshots of the cache can be reused. Vision models carry position state
    /// alongside the cache, so they always prefill the whole prompt.
    private var reusesCache = false
    private var loaded: (directory: URL, id: String)?
    private var pressureSource: DispatchSourceMemoryPressure?
    private let cache = PromptCache()
    private static let log = Logger(subsystem: "io.github.maxmusing.almanac", category: "model")

    /// Recovery promotes tool calls written in a neighbouring dialect (Qwen3.5 drifting to
    /// Hermes JSON, a missing closing tag) instead of leaking them into the answer.
    private static let parameters = GenerateParameters(
        maxTokens: 2048, temperature: 0.6, topP: 0.95, toolCallPolicy: .init(recovery: .permissive))

    /// While the model runs, its weights and cache stay resident instead of being paged out
    /// under memory pressure (mid-answer stalls); the limit drops back once it's idle.
    private static let wiredPolicy = WiredFixedPolicy(limit: GPU.maxRecommendedWorkingSetBytes() ?? 0)

    private static func wired<R>(_ body: () async throws -> R) async rethrows -> R {
        guard wiredPolicy.bytes > 0 else { return try await body() }
        return try await WiredMemoryTicket(size: wiredPolicy.bytes, policy: wiredPolicy).withWiredLimit(body)
    }

    var imageInput: ImageInputSpec? {
        isReady && plan.visionLoads ? imageSpec : nil
    }

    func load(modelDirectory: URL, modelID: String) async throws {
        await unload()
        plan = EngineLoadPlan(textLoads: true, visionLoads: allowsVision)
        imageSpec = ImageInputSpec(modelDirectory: modelDirectory, physicalMemory: ProcessInfo.processInfo.physicalMemory)
        try await open(.text, directory: modelDirectory)
        loaded = (modelDirectory, modelID)
        modelName = modelID
        isReady = true
        installMemoryPressureHandler()
    }

    /// Unloads whichever load is in memory, text or vision.
    func unload() async {
        removeMemoryPressureHandler()
        cache.clear()
        container = nil
        isReady = false
        modelName = nil
        MLX.Memory.clearCache()
    }

    /// Loads `wanted` from `directory` in place of the load in memory, never holding both: the old
    /// one is dropped (once nothing runs on it) and its buffers freed before the new one loads.
    /// A text load the text loader can't read falls back to the vision load, as it always has.
    private func open(_ wanted: EngineContainerKind, directory: URL) async throws {
        if let old = container {
            await old.perform { _ in }
            container = nil
        }
        cache.clear()
        MLX.Memory.clearCache()
        let tokenizerLoader = HuggingFaceTokenizerLoader()
        if wanted == .text && plan.textLoads {
            do {
                container = try await LLMModelFactory.shared.loadContainer(from: directory, using: tokenizerLoader)
                kind = .text
                reusesCache = true
                return
            } catch {
                plan.textLoads = false
            }
        }
        container = try await VLMModelFactory.shared.loadContainer(from: directory, using: tokenizerLoader)
        kind = .vision
        reusesCache = false
    }

    /// The model, loading it again if memory pressure unloaded it since. With `messages`, the load
    /// that conversation needs (`EngineLoadPlan`), swapping text and vision loads when it differs;
    /// without, whichever load was last in memory, so prewarming never swaps.
    private func readyContainer(for messages: [EngineMessage]? = nil) async throws -> ModelContainer? {
        guard let loaded else { return container }
        let wanted = messages.map { plan.container(for: $0) } ?? kind
        if let container, kind == wanted { return container }
        let reloading = container == nil
        defer {
            if reloading && container != nil {
                modelName = loaded.id
                isReady = true
                installMemoryPressureHandler()
            }
        }
        do {
            try await open(wanted, directory: loaded.directory)
        } catch let error where wanted == .vision && plan.textLoads {
            // The model can't be read with its vision tower: answer without photos from now on.
            Self.log.error("Vision load failed: \(String(describing: error), privacy: .public)")
            plan.visionLoads = false
            try await open(.text, directory: loaded.directory)
            throw MLXEngineError.cantReadImages
        }
        return container
    }

    func prewarm(messages: [EngineMessage], tools: [EngineToolSpec]) {
        let thinking = enableThinking
        let cache = self.cache
        Task(priority: .utility) {
            guard reusesCache, let container = try? await readyContainer() else { return }
            let request = Request(messages: messages, tools: tools, thinking: thinking)
            try? await container.perform(nonSendable: request) { context, request in
                let prompt = try await request.tokens(context)
                guard !cache.covers(prompt) else { return }
                _ = try await Self.wired {
                    try await Self.prefixCache(for: prompt, request: request, context: context, store: cache)
                }
            }
        }
    }

    func stream(
        messages: [EngineMessage],
        tools: [EngineToolSpec]
    ) -> AsyncThrowingStream<EngineStreamEvent, Error> {
        let thinking = enableThinking
        let cache = self.cache
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    guard let container = try await readyContainer(for: messages) else {
                        continuation.yield(.init(kind: .error("The model isn't loaded yet.")))
                        continuation.finish()
                        return
                    }
                    let request = Request(
                        messages: visible(messages), tools: tools, thinking: thinking, imagePixels: imageSpec.maxPixels)
                    // A pass with photos prefills everything: the vision load never reuses the cache.
                    let reuses = reusesCache && !request.hasImages
                    try await container.perform(nonSendable: request) { context, request in
                        try await Self.wired {
                            try await Self.generate(
                                request, context: context, store: reuses ? cache : nil, continuation: continuation)
                        }
                    }
                    continuation.yield(.init(kind: .finished))
                    continuation.finish()
                } catch {
                    continuation.yield(.init(kind: .error(error.localizedDescription)))
                    continuation.finish()
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// The conversation as the loaded model gets it: the newest photos that fit, older ones as a
    /// note; or, when the load can't read photos, a note in their place.
    private func visible(_ messages: [EngineMessage]) -> [EngineMessage] {
        if plan.readsImages(with: kind) { return ImageHistory.fitting(messages, spec: imageSpec) }
        return ImageHistory.withoutImages(messages, note: ImageHistory.unreadableNote)
    }

    /// One model pass: the longest cached prefix, then the rest of the prompt, then decoding.
    /// A pass with photos hands the model the whole prepared input (pixels and image grid too).
    private static func generate(
        _ request: Request, context: ModelContext, store: PromptCache?,
        continuation: AsyncThrowingStream<EngineStreamEvent, Error>.Continuation
    ) async throws {
        let started = Date()
        let prepared = try await request.input(context)
        let prompt = prepared.text.tokens.flattened().asArray(Int.self)
        var kvCache: [KVCache]
        var cached = 0
        if let store, let hit = store.take(prompt) {
            (kvCache, cached) = hit
        } else if let store, let prefix = try await prefixCache(for: prompt, request: request, context: context, store: store) {
            (kvCache, cached) = prefix
        } else {
            kvCache = try context.model.newCache(parameters: parameters)
        }
        let setup = Date().timeIntervalSince(started)

        let input = request.hasImages ? prepared : LMInput(tokens: MLXArray(Array(prompt[cached...])))
        let iterator = try TokenIterator(input: input, model: context.model, cache: kvCache, parameters: parameters)
        let ledger = TokenLedger()
        let primed = request.thinking && promptEndsInsideReasoning(prompt, context: context)
        let handler = RecordingHandler(
            base: TextToolTokenLoopHandler(
                tokenizer: context.tokenizer,
                stopStrings: context.configuration.effectiveStopStrings,
                format: context.configuration.toolCallFormat ?? .json,
                tools: request.toolSpecs,
                toolCallPolicy: parameters.toolCallPolicy,
                reasoning: context.configuration.reasoningConfig.map { (config: $0, primedInside: primed) }),
            ledger: ledger)
        let (events, generation) = generateLoopTask(
            promptTokenCount: input.text.tokens.size, modelConfiguration: context.configuration,
            tokenizer: context.tokenizer, iterator: iterator, handler: handler)

        var calls: [EngineToolCall] = []
        for await event in events {
            if Task.isCancelled { break }
            switch event {
            case .chunk(let chunk):
                continuation.yield(.init(kind: .text(chunk)))
            case .reasoning(let text):
                continuation.yield(.init(kind: .thinking(text)))
            case .toolCall(let call):
                calls.append(engineToolCall(call))
            case .rejectedToolCall(let rejected):
                continuation.yield(.init(kind: .rejectedToolCall(rejected.rawTextPreview)))
            case .info(let info):
                continuation.yield(
                    .init(
                        kind: .usage(
                            EngineUsage(
                                promptTokens: prompt.count, promptSeconds: info.promptTime + setup,
                                generatedTokens: info.generationTokenCount, generateSeconds: info.generateTime,
                                reasoningTokens: info.reasoningTokenCount, cachedPromptTokens: cached,
                                setupSeconds: setup))))
            default:
                break
            }
        }
        await generation.value
        if !calls.isEmpty {
            continuation.yield(.init(kind: .toolCalls(calls)))
            // The tool results come next; they extend exactly what the cache now holds.
            let processed = processedTokens(kvCache) - prompt.count
            if let store, !Task.isCancelled, processed >= 0, processed <= ledger.tokens.count {
                store.keepAnswer(tokens: prompt + ledger.tokens.prefix(processed), cache: kvCache)
            }
        }
    }

    /// A copy of the cache holding the start every prompt shares (system prompt, tool schemas
    /// and the first user turn's opening), prefilling and keeping it if it isn't cached yet.
    private static func prefixCache(
        for prompt: [Int], request: Request, context: ModelContext, store: PromptCache
    ) async throws -> (cache: [KVCache], tokens: Int)? {
        guard let system = request.messages.first, system.role == .system else { return nil }
        // Two one-word questions render identically up to the question itself.
        let probes = try await [EngineMessage(role: .user, content: "a"), EngineMessage(role: .user, content: "b")]
            .asyncMap { try await Request(messages: [system, $0], tools: request.tools, thinking: request.thinking).tokens(context) }
        let shared = commonPrefix(probes[0], probes[1])
        let length = min(shared, commonPrefix(Array(probes[0].prefix(shared)), prompt))
        // Leave at least one token of the prompt for the pass that generates from it.
        guard length > 0, length < prompt.count else { return nil }
        let prefix = Array(prompt.prefix(length))
        let kvCache = try context.model.newCache(parameters: parameters)
        // Building the iterator prefills every token it's given; its first sample is unused.
        _ = try TokenIterator(
            input: LMInput(tokens: MLXArray(prefix)), model: context.model, cache: kvCache, parameters: parameters)
        eval(kvCache.flatMap(\.state))
        store.keepPrefix(tokens: prefix, cache: kvCache)
        return (kvCache, length)
    }

    /// Tokens the cache holds, read off the attention layers: recurrent layers don't count positions.
    private static func processedTokens(_ cache: [KVCache]) -> Int {
        let attention = cache.filter { !($0 is ArraysCache) }.map(\.offset)
        return (attention.isEmpty ? cache.map(\.offset) : attention).min() ?? 0
    }

    private static func commonPrefix(_ a: [Int], _ b: [Int]) -> Int {
        zip(a, b).prefix { $0 == $1 }.count
    }

    /// Whether the generation prompt opens a thinking block (thinking on), so the first
    /// tokens are reasoning.
    private static func promptEndsInsideReasoning(_ prompt: [Int], context: ModelContext) -> Bool {
        guard let config = context.configuration.reasoningConfig else { return false }
        let tail = context.tokenizer.decode(tokenIds: Array(prompt.suffix(8)))
        guard let open = tail.range(of: config.startDelimiter, options: .backwards) else { return false }
        return !tail[open.upperBound...].contains(config.endDelimiter)
    }

    /// Runs on the same serial model access as answers, so it waits for one in progress
    /// instead of competing with it. Text only, on whichever load is in memory: it never loads
    /// the vision one.
    func complete(messages: [EngineMessage], maxTokens: Int) -> Task<String, Error> {
        let container = self.container
        let request = Request(messages: ImageHistory.withoutImages(messages, note: nil), tools: [], thinking: false)
        return Task.detached(priority: .utility) {
            guard let container else { throw CancellationError() }
            return try await container.perform(nonSendable: request) { context, request in
                try Task.checkCancellation()
                let input = LMInput(tokens: MLXArray(try await request.tokens(context)))
                let iterator = try TokenIterator(
                    input: input, model: context.model,
                    parameters: GenerateParameters(maxTokens: maxTokens, temperature: 0.3, topP: 0.9))
                let (events, generation) = generateLoopTask(
                    promptTokenCount: input.text.tokens.size, modelConfiguration: context.configuration,
                    tokenizer: context.tokenizer, iterator: iterator,
                    handler: TextToolTokenLoopHandler(
                        tokenizer: context.tokenizer, stopStrings: context.configuration.effectiveStopStrings,
                        format: context.configuration.toolCallFormat ?? .json))
                var text = ""
                for await event in events {
                    if case .chunk(let chunk) = event { text += chunk }
                }
                await generation.value
                try Task.checkCancellation()
                return text
            }
        }
    }

    /// Returns once no generation is running.
    nonisolated(nonsending) func idle() async {
        await container?.perform { _ in }
    }

    fileprivate static func chatMessage(_ m: EngineMessage) -> Chat.Message {
        switch m.role {
        case .system:
            return .system(m.content)
        case .user:
            return .user(m.content, images: m.images.map { .url($0.url) })
        case .assistant:
            let calls = m.toolCalls.map { call in
                ToolCall(
                    function: .init(name: call.name, arguments: arguments(call.argumentsJSON)),
                    id: call.id)
            }
            return .assistant(m.content, toolCalls: calls.isEmpty ? nil : calls)
        case .tool:
            // Pictures of scanned pages ride on the tool result itself: Qwen3.5's template renders
            // a tool message's content like a user turn's, vision pads included (see `ScannedPages`).
            var message = Chat.Message.tool(m.content, id: m.toolCallID, name: m.name)
            message.images = m.images.map { .url($0.url) }
            return message
        }
    }

    private static func arguments(_ json: String) -> [String: any Sendable] {
        guard let data = json.data(using: .utf8),
            let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return [:] }
        return sendable(obj) as? [String: any Sendable] ?? [:]
    }

    private static func sendable(_ value: Any) -> any Sendable {
        switch value {
        case let d as [String: Any]: return d.mapValues { sendable($0) } as [String: any Sendable]
        case let a as [Any]: return a.map { sendable($0) } as [any Sendable]
        case let s as String: return s
        case let n as NSNumber: return n.doubleValue
        default: return String(describing: value)
        }
    }

    fileprivate static func toolSpec(_ spec: EngineToolSpec) -> ToolSpec {
        [
            "type": "function",
            "function": [
                "name": spec.name,
                "description": spec.description,
                "parameters": sendable(spec.parametersJSONSchema),
            ] as [String: any Sendable],
        ]
    }

    private static func engineToolCall(_ call: ToolCall) -> EngineToolCall {
        let args = call.function.arguments.mapValues { $0.anyValue }
        let data = (try? JSONSerialization.data(withJSONObject: args)) ?? Data("{}".utf8)
        return EngineToolCall(
            id: call.id ?? UUID().uuidString, name: call.function.name,
            argumentsJSON: String(data: data, encoding: .utf8) ?? "{}")
    }

    private func installMemoryPressureHandler() {
        removeMemoryPressureHandler()
        let source = DispatchSource.makeMemoryPressureSource(
            eventMask: [.critical], queue: .main)
        source.setEventHandler { [weak self] in
            Task { await self?.unload() }
        }
        source.resume()
        pressureSource = source
    }

    private func removeMemoryPressureHandler() {
        pressureSource?.cancel()
        pressureSource = nil
    }
}

/// What one pass renders: the conversation, the tools, and whether thinking is on.
private struct Request: @unchecked Sendable {
    var messages: [EngineMessage]
    var tools: [EngineToolSpec]
    var thinking: Bool
    /// The most pixels the processor may give one photo (it resizes anything bigger).
    var imagePixels: Int? = nil

    var toolSpecs: [ToolSpec]? { tools.isEmpty ? nil : tools.map(MLXEngine.toolSpec) }
    var hasImages: Bool { messages.contains { !$0.images.isEmpty } }

    /// The prompt as the model's chat template renders it, ending with the generation prompt: the
    /// same system prompt, tools and thinking switch with or without photos. With photos it also
    /// carries their pixels and image grid, and each photo's pad tokens.
    func input(_ context: ModelContext) async throws -> LMInput {
        let input = UserInput(
            chat: messages.map(MLXEngine.chatMessage),
            processing: .init(maxPixels: hasImages ? imagePixels : nil),
            tools: toolSpecs,
            additionalContext: ["enable_thinking": thinking])
        return try await context.processor.prepare(input: input)
    }

    func tokens(_ context: ModelContext) async throws -> [Int] {
        try await input(context).text.tokens.flattened().asArray(Int.self)
    }
}

enum MLXEngineError: LocalizedError {
    case cantReadImages

    var errorDescription: String? {
        switch self {
        case .cantReadImages: ImageHistory.cantReadMessage
        }
    }
}

/// Snapshots of the KV cache, keyed by the exact tokens each holds. A prompt that starts with
/// a snapshot's tokens prefills only the rest. Qwen3.5's recurrent layers can't be rewound,
/// so a snapshot is only ever extended, never trimmed back to a shorter prefix.
final class PromptCache: @unchecked Sendable {
    private struct Entry {
        var tokens: [Int]
        var cache: [KVCache]
    }

    private let lock = NSLock()
    /// The start every prompt shares. Each use gets its own copy; copies share arrays until written.
    private var prefix: Entry?
    /// The answer waiting on its tool results. Used once: any other prompt drops it.
    private var answer: Entry?

    /// A cache the caller owns that holds the longest snapshot `prompt` extends, and its length.
    func take(_ prompt: [Int]) -> (cache: [KVCache], tokens: Int)? {
        lock.withLock {
            defer { answer = nil }
            if let answer, prompt.count > answer.tokens.count, prompt.starts(with: answer.tokens) {
                return (answer.cache, answer.tokens.count)
            }
            if let prefix, prompt.count > prefix.tokens.count, prompt.starts(with: prefix.tokens) {
                return (prefix.cache.map { $0.copy() }, prefix.tokens.count)
            }
            return nil
        }
    }

    /// Whether the shared start of `prompt` is already cached.
    func covers(_ prompt: [Int]) -> Bool {
        lock.withLock { prefix.map { prompt.count > $0.tokens.count && prompt.starts(with: $0.tokens) } ?? false }
    }

    /// Keeps `cache` as the shared start; the caller goes on using its own copy.
    func keepPrefix(tokens: [Int], cache: [KVCache]) {
        let copy = cache.map { $0.copy() }
        lock.withLock { prefix = Entry(tokens: tokens, cache: copy) }
    }

    func keepAnswer(tokens: [Int], cache: [KVCache]) {
        lock.withLock { answer = Entry(tokens: tokens, cache: cache) }
    }

    func clear() {
        lock.withLock {
            prefix = nil
            answer = nil
        }
    }
}

/// Every token the iterator returned, stop tokens included: each one is in the cache by then.
private final class TokenLedger: @unchecked Sendable {
    var tokens: [Int] = []
}

/// Decodes text and tool calls like `TextToolTokenLoopHandler`, and records the tokens.
private struct RecordingHandler: TokenLoopHandler {
    typealias Output = Generation
    var base: TextToolTokenLoopHandler
    let ledger: TokenLedger

    var additionalStopTokenIDs: Set<Int> { base.additionalStopTokenIDs }
    var receivesStopTokens: Bool { true }
    var canEndForSteering: Bool { base.canEndForSteering }

    mutating func onToken(
        _ token: Int, logProbabilities: DeferredTokenLogProbabilities?, emit: (sending Generation) -> Bool
    ) -> TokenLoopDisposition {
        ledger.tokens.append(token)
        return base.onToken(token, logProbabilities: logProbabilities, emit: emit)
    }

    mutating func onStopToken(
        _ token: Int, logProbabilities: DeferredTokenLogProbabilities?, emit: (sending Generation) -> Bool
    ) -> TokenLoopDisposition {
        ledger.tokens.append(token)
        return base.onStopToken(token, logProbabilities: logProbabilities, emit: emit)
    }

    mutating func onGenerationEnd(emit: (sending Generation) -> Bool) -> TokenLoopDisposition {
        base.onGenerationEnd(emit: emit)
    }

    func infoEvent(_ info: GenerateCompletionInfo) -> Generation {
        base.infoEvent(info)
    }
}

extension Sequence {
    fileprivate func asyncMap<T>(_ transform: (Element) async throws -> T) async rethrows -> [T] {
        var out: [T] = []
        for element in self { out.append(try await transform(element)) }
        return out
    }
}
