import Foundation

enum AIProvider: String, CaseIterable, Identifiable, Sendable {
    case anthropic = "Anthropic"
    case google = "Google"

    var id: String { rawValue }

    static func forModel(_ id: String) -> AIProvider {
        AIKnownModel.named(id)?.provider ?? (id.lowercased().hasPrefix("gemini-") ? .google : .anthropic)
    }
}

typealias AIStreamingRequest = (_ system: String, _ messages: [ChatMessage], _ maxTokens: Int) -> AsyncThrowingStream<String, Error>
typealias AILiveStreamingRequest = (_ request: LiveRequest) -> AsyncThrowingStream<String, Error>
typealias AICachedStreamingRequest = (_ request: AICachedRequest, _ maxTokens: Int) -> AsyncThrowingStream<String, Error>

/// One question about a large, reusable material (Analysis with Claude): the system prompt, the
/// material and the closing question, kept apart so a provider that can caches the first two
/// (Anthropic: `cache_control` on the system block and the material block) and an Analyze again
/// with another focus re-reads them from the cache. Providers without that read `flattened`.
struct AICachedRequest: Equatable, Sendable {
    var system: String
    var material: String
    var question: String
    /// The material then the question, as one message.
    var flattened: String { material + question }
}

struct AITransport {
    var generate: AIStructuredRequest
    var stream: AIStreamingRequest
    var live: AILiveStreamingRequest
    var cachedStream: AICachedStreamingRequest = { _, _ in AsyncThrowingStream { $0.finish(throwing: LibraryAIError.noKey) } }
    var vision: AIImageStructuredRequest = { _, _, _, _ in throw LibraryAIError.noKey }
    var visionStream: AIImageStreamingRequest = { _, _, _, _ in AsyncThrowingStream { $0.finish(throwing: LibraryAIError.noKey) } }
}

/// The one provider-neutral route used by every AI feature. It chooses a provider from the
/// selected model, reads only that provider's key, and exposes the same structured, streaming
/// and Live interfaces to callers. Provider-specific request details stay in the clients.
struct AIRouter {
    enum Feature {
        case markupRevision
    }

    enum Effort: Equatable {
        case standard
        case extended
    }

    struct FeaturePolicy: Equatable {
        var model: String
        var effort: Effort
    }

    var key: (AIProvider) -> String?
    var transport: (_ provider: AIProvider, _ key: String, _ model: String) -> AITransport

    init(key: @escaping (AIProvider) -> String? = AIRouter.keychainKey,
         transport: @escaping (AIProvider, String, String) -> AITransport = AIRouter.productionTransport) {
        self.key = key
        self.transport = transport
    }

    func resolved(model: String) -> AITransport? {
        let provider = AIProvider.forModel(model)
        guard let apiKey = key(provider)?.trimmingCharacters(in: .whitespacesAndNewlines), !apiKey.isEmpty else { return nil }
        return transport(provider, apiKey, model)
    }

    func structured(model: String) -> AIStructuredRequest? { resolved(model: model)?.generate }

    func stream(model: String, maxTokens: Int = 8192) -> ChatEngine.Stream? {
        guard let request = resolved(model: model)?.stream else { return nil }
        return { system, messages in request(system, messages, maxTokens) }
    }

    /// A long reply as one text (the AI Doc): the streaming route, so a large `maxTokens` never
    /// meets the request timeout, the pieces collected; a `max_tokens` or `refusal` stop throws
    /// `LibraryAIError.stopped` and nothing partial is returned. Free text: the schema is ignored.
    func longform(model: String, maxTokens: Int) -> AIStructuredRequest? {
        stream(model: model, maxTokens: maxTokens).map(Self.collected)
    }

    /// `stream`'s pieces joined into one reply.
    static func collected(_ stream: @escaping ChatEngine.Stream) -> AIStructuredRequest {
        { system, input, _ in
            var text = ""
            for try await piece in stream(system, [ChatMessage(role: .user, text: input)]) { text += piece }
            return text
        }
    }

    func live(model: String) -> AILiveStreamingRequest? { resolved(model: model)?.live }

    func cachedStream(model: String, maxTokens: Int = 8192) -> ((AICachedRequest) -> AsyncThrowingStream<String, Error>)? {
        guard let request = resolved(model: model)?.cachedStream else { return nil }
        return { request($0, maxTokens) }
    }

    func vision(model: String) -> AIImageStructuredRequest? { resolved(model: model)?.vision }

    static func policy(for feature: Feature) -> FeaturePolicy {
        switch feature {
        case .markupRevision:
            FeaturePolicy(model: AIModels.standard.thinking, effort: .extended)
        }
    }

    func vision(for feature: Feature) -> AIImageStructuredRequest? {
        resolved(model: Self.policy(for: feature).model)?.vision
    }

    func visionStream(for feature: Feature) -> AIImageStreamingRequest? {
        resolved(model: Self.policy(for: feature).model)?.visionStream
    }

    private static func keychainKey(_ provider: AIProvider) -> String? {
        switch provider {
        case .anthropic: KeychainItem.libraryAIKey.read()
        case .google: KeychainItem.googleAIKey.read()
        }
    }

    private static func productionTransport(provider: AIProvider, key: String, model: String) -> AITransport {
        switch provider {
        case .anthropic:
            let client = AIClient(apiKey: key, model: model)
            return AITransport(
                generate: { try await client.generate(system: $0, input: $1, outputSchema: $2) },
                stream: { client.stream(system: $0, messages: $1, maxTokens: $2) },
                live: { client.streamLive($0) },
                cachedStream: { client.streamCached($0, maxTokens: $1) },
                vision: { try await client.generateVision(system: $0, input: $1, images: $2, outputSchema: $3) },
                visionStream: { client.streamVision(system: $0, input: $1, images: $2, outputSchema: $3) }
            )
        case .google:
            let client = GeminiClient(apiKey: key, model: model)
            return AITransport(
                generate: { try await client.generate(system: $0, input: $1, outputSchema: $2) },
                stream: { client.stream(system: $0, messages: $1, maxTokens: $2) },
                live: { client.stream($0) },
                // Gemini has no cache breakpoints here: the material and the question go as one message.
                cachedStream: { client.stream(system: $0.system, messages: [ChatMessage(role: .user, text: $0.flattened)], maxTokens: $1) },
                vision: { try await client.generateVision(system: $0, input: $1, images: $2, outputSchema: $3) }
            )
        }
    }
}
