import Foundation

public enum WireFormat: String, Codable, Sendable { case openAI, anthropic }

/// Everything needed to talk to one AI endpoint.
public struct AIConfig: Sendable, Hashable {
    public var providerID: String
    public var providerName: String
    public var format: WireFormat
    public var baseURL: URL
    public var model: String
    public var apiKey: String
    /// Whether the model can look at images; if not, only the on-device analysis text is sent.
    public var supportsVision: Bool
    /// Whether to request `response_format: json_object` (OpenAI-style).
    public var jsonMode: Bool
    public var isLocal: Bool

    public var displayName: String { "\(providerName) · \(model)" }
}

public struct ProviderPreset: Sendable, Identifiable, Hashable {
    public let id: String
    public let name: String
    public let format: WireFormat
    public let baseURL: String
    public let defaultModel: String
    public let needsKey: Bool
    public let supportsVision: Bool
    public let jsonMode: Bool
    public let isLocal: Bool
    public let keyHelpURL: String?
    public let note: String

    public static let all: [ProviderPreset] = [
        .init(id: "ollama", name: "Ollama (local)", format: .openAI, baseURL: "http://127.0.0.1:11434/v1",
              defaultModel: "qwen2.5vl:7b", needsKey: false, supportsVision: true, jsonMode: true, isLocal: true,
              keyHelpURL: "https://ollama.com/download",
              note: "Free and private. Install Ollama, then e.g. `ollama pull qwen2.5vl:7b` or `gemma3`. Pick a vision model."),
        .init(id: "lmstudio", name: "LM Studio (local)", format: .openAI, baseURL: "http://127.0.0.1:1234/v1",
              defaultModel: "qwen2.5-vl-7b-instruct", needsKey: false, supportsVision: true, jsonMode: false, isLocal: true,
              keyHelpURL: "https://lmstudio.ai",
              note: "Free and private. Load a vision model in LM Studio and start its local server."),
        .init(id: "gemini", name: "Google Gemini", format: .openAI,
              baseURL: "https://generativelanguage.googleapis.com/v1beta/openai",
              defaultModel: "gemini-3.8-flash", needsKey: true, supportsVision: true, jsonMode: true, isLocal: false,
              keyHelpURL: "https://aistudio.google.com/apikey", note: "Fast and inexpensive; has a free tier."),
        .init(id: "claude", name: "Anthropic Claude", format: .anthropic, baseURL: "https://api.anthropic.com/v1",
              defaultModel: "claude-haiku-5-5", needsKey: true, supportsVision: true, jsonMode: false, isLocal: false,
              keyHelpURL: "https://console.anthropic.com/settings/keys", note: "Excellent image understanding."),
        .init(id: "groq", name: "Groq", format: .openAI, baseURL: "https://api.groq.com/openai/v1",
              defaultModel: "meta-llama/llama-4-scout-17b-16e-instruct", needsKey: true, supportsVision: true,
              jsonMode: true, isLocal: false, keyHelpURL: "https://console.groq.com/keys", note: "Very fast; has a free tier."),
        .init(id: "deepseek", name: "DeepSeek", format: .openAI, baseURL: "https://api.deepseek.com/v1",
              defaultModel: "deepseek-chat", needsKey: true, supportsVision: false, jsonMode: true, isLocal: false,
              keyHelpURL: "https://platform.deepseek.com/api_keys",
              note: "Text only: it receives the on-device analysis (labels, light, EXIF) instead of the image."),
        .init(id: "openai", name: "OpenAI", format: .openAI, baseURL: "https://api.openai.com/v1",
              defaultModel: "gpt-4.1-mini", needsKey: true, supportsVision: true, jsonMode: true, isLocal: false,
              keyHelpURL: "https://platform.openai.com/api-keys", note: ""),
        .init(id: "openrouter", name: "OpenRouter", format: .openAI, baseURL: "https://openrouter.ai/api/v1",
              defaultModel: "google/gemini-2.5-flash", needsKey: true, supportsVision: true, jsonMode: true, isLocal: false,
              keyHelpURL: "https://openrouter.ai/keys", note: "One key for many models."),
        .init(id: "custom", name: "Custom (OpenAI-compatible)", format: .openAI, baseURL: "http://localhost:8080/v1",
              defaultModel: "", needsKey: false, supportsVision: true, jsonMode: false, isLocal: false,
              keyHelpURL: nil, note: "Any server with an OpenAI-compatible /chat/completions endpoint."),
    ]

    public static func preset(id: String) -> ProviderPreset? { all.first { $0.id == id } }

    public func config(model: String? = nil, baseURL: String? = nil, apiKey: String = "",
                       supportsVision: Bool? = nil) -> AIConfig {
        let base = Self.normalizedURL(baseURL ?? "", local: isLocal) ?? URL(string: self.baseURL)!
        var m = (model ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if m.isEmpty { m = defaultModel }
        // Gemini's model list returns "models/gemini-…"; the chat endpoint wants the bare id.
        if id == "gemini", m.hasPrefix("models/") { m = String(m.dropFirst("models/".count)) }
        return AIConfig(providerID: id, providerName: name, format: format, baseURL: base,
                        model: m, apiKey: KeychainStore.clean(apiKey),
                        supportsVision: supportsVision ?? self.supportsVision, jsonMode: jsonMode, isLocal: isLocal)
    }

    /// Trims a typed server URL, adds a missing scheme and drops a trailing "/chat/completions"
    /// or "/" so paths can be appended. Automatically appends "/v1" when a bare host:port is typed
    /// for local OpenAI-compatible servers (Ollama / LM Studio). nil if empty or unusable.
    public static func normalizedURL(_ raw: String, local: Bool) -> URL? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        if !s.contains("://") { s = (local || s.hasPrefix("localhost") || s.hasPrefix("127.") ? "http://" : "https://") + s }
        for suffix in ["/chat/completions", "/completions", "/messages", "/models", "/"] where s.hasSuffix(suffix) { s.removeLast(suffix.count) }
        guard var u = URL(string: s), u.host?.isEmpty == false else { return nil }
        // Ollama's native API ("…:11434/api", "/api/chat", "/api/tags", …) → its OpenAI-compatible "/v1".
        if u.port == 11434 || local, u.path == "/api" || u.path.hasPrefix("/api/") {
            u = u.deletingLastPathComponent()
            while u.path.hasPrefix("/api") { u = u.deletingLastPathComponent() }
        }
        if (u.path.isEmpty || u.path == "/"), (local || u.port == 11434 || u.port == 1234) {
            u.appendPathComponent("v1")
        }
        return u
    }

    /// Model ids that can't answer chat requests (speech, TTS, embeddings, image/video generation,
    /// moderation). Picking one from the model list gives confusing errors, so they're hidden there
    /// and rejected with a clear message.
    public static func isNonChatModel(_ id: String) -> Bool {
        let m = id.lowercased()
        let markers = ["whisper", "tts", "playai", "orpheus", "embed", "guard", "imagen", "veo-", "/veo", "aqa",
                       "-image", "image-generation", "dall-e", "moderation", "transcribe", "audio", "native-audio", "live-"]
        return markers.contains { m.contains($0) } || m.hasPrefix("veo")
    }
}
