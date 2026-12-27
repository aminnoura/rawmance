import Foundation

public enum AIError: LocalizedError {
    case http(Int, String)
    case badResponse(String)
    case noJSON(String)
    case missingKey
    case notChatModel(String)
    case network(URLError, host: String)
    case emptyReply(truncated: Bool, thinking: Bool)

    /// The human-readable "message" inside an error body, for both `{"error":{…}}` and the
    /// `[{"error":{…}}]` form Gemini uses. nil if the body isn't JSON.
    static func serverMessage(_ body: String) -> String? {
        guard let json = try? JSONSerialization.jsonObject(with: Data(body.utf8)) else { return nil }
        let obj = (json as? [[String: Any]])?.first ?? (json as? [String: Any])
        if let err = obj?["error"] as? [String: Any], let m = err["message"] as? String { return m }
        if let err = obj?["error"] as? String { return err }
        return obj?["message"] as? String
    }

    /// The replacement a provider names when retiring a model ("…use models/gemini-3.8-flash…").
    public static func suggestedModel(_ message: String) -> String? {
        guard let r = message.range(of: #"use (models/)?[A-Za-z0-9][A-Za-z0-9._-]*[A-Za-z0-9]"#, options: .regularExpression)
        else { return nil }
        var m = String(message[r].dropFirst(4))
        if m.hasPrefix("models/") { m.removeFirst(7) }
        return m.contains("-") ? m : nil
    }

    /// Errors where a local server (Ollama / LM Studio / llama.cpp) answered but its model runner
    /// crashed: retrying won't help, restarting or updating the server, or another model, will.
    static func isLocalRunnerCrash(_ message: String) -> Bool {
        let m = message.lowercased()
        return ["runner failed", "runner process has terminated", "mlx", "metal::", "unable to load kernel",
                "llama runner", "model failed to load", "panic:"].contains { m.contains($0) }
    }

    public var errorDescription: String? {
        switch self {
        case .http(let code, let body):
            let message = Self.serverMessage(body) ?? String(body.prefix(300))
            let hint: String
            switch code {
            case 401, 403: hint = "Check the API key."
            case 404 where Self.suggestedModel(message) != nil,
                 400 where Self.suggestedModel(message) != nil:
                hint = "Type “\(Self.suggestedModel(message)!)” in the Model field (or clear it to use the default)."
            case 404: hint = "Check the model name and Server URL."
            case 429:
                hint = message.contains("limit: 0")
                    ? "This model has no free quota on your plan. Clear the Model field to use the default free model, or enable billing."
                    : "Rate limit or quota reached. Wait a minute and try again, or pick a model with a higher free limit."
            case 500...599 where Self.isLocalRunnerCrash(message):
                hint = "The server is reachable, but the model crashed while loading (a bug in the local server, not in Rawmance). "
                    + "Quit Ollama completely and start it again (if `ps aux | grep \"ollama serve\"` still shows an old server, stop it), "
                    + "update Ollama, or try a different model."
            case 500...599: hint = "The provider is having problems; try again shortly."
            default: hint = ""
            }
            return "HTTP \(code): \(message.prefix(400))" + (hint.isEmpty ? "" : "\n\(hint)")
        case .badResponse(let s): return "Unexpected response: \(s.prefix(300))"
        case .noJSON(let s):
            let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
            return t.isEmpty ? "The model returned an empty answer. Try again, or pick another model."
                             : "The model didn't return JSON: \(t.prefix(200))"
        case .emptyReply(let truncated, let thinking):
            if thinking || truncated {
                return "The model spent its whole answer \(thinking ? "thinking" : "budget") and returned no edit. "
                    + "Pick a model without a thinking mode (e.g. qwen2.5vl:7b), or turn thinking off in the server."
            }
            return "The model returned an empty answer. Try again, or pick another model."
        case .missingKey: return "No API key set for this provider."
        case .notChatModel(let m):
            return "“\(m)” is not a chat model (it's for speech, images, embeddings or moderation). Clear the Model field to use the default, or pick a chat/vision model."
        case .network(let e, let host):
            let why: String
            switch e.code {
            case .timedOut: why = "the request timed out"
            case .notConnectedToInternet: why = "this Mac is offline"
            case .cannotFindHost, .dnsLookupFailed: why = "the server name couldn't be found (check the Server URL)"
            case .cannotConnectToHost: why = "nothing answered (for local servers: is it running?)"
            case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate,
                 .serverCertificateNotYetValid, .serverCertificateHasUnknownRoot, .clientCertificateRejected:
                why = "the secure connection failed (a VPN, proxy or firewall may be intercepting it)"
            case .networkConnectionLost: why = "the connection dropped"
            case .unsupportedURL, .badURL: why = "the Server URL is not valid"
            case .appTransportSecurityRequiresSecureConnection: why = "plain http is only allowed for local servers; use https"
            default: why = e.localizedDescription
            }
            return "Couldn't reach \(host): \(why). [URLError \(e.code.rawValue)]"
        }
    }
}

/// Minimal chat client for OpenAI-compatible APIs (Ollama, LM Studio, Gemini, Groq, DeepSeek,
/// OpenAI, OpenRouter, custom) and Anthropic's Messages API. One request = one "AI call".
public struct AIClient: Sendable {
    public let config: AIConfig
    let session: URLSession

    public init(config: AIConfig) {
        self.config = config
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = config.isLocal ? 300 : 90 // local models may need to load first
        c.timeoutIntervalForResource = 600
        session = URLSession(configuration: c)
    }

    /// Sends one prompt (optionally with a JPEG) and returns the model's text reply.
    public func complete(system: String, user: String, imageJPEG: Data?, maxTokens: Int = 700) async throws -> String {
        let presetNeedsKey = ProviderPreset.preset(id: config.providerID)?.needsKey ?? false
        if presetNeedsKey && config.apiKey.isEmpty { throw AIError.missingKey }
        if ProviderPreset.isNonChatModel(config.model) { throw AIError.notChatModel(config.model) }
        let image = config.supportsVision ? imageJPEG : nil
        switch config.format {
        case .openAI: return try await openAI(system: system, user: user, image: image, maxTokens: maxTokens)
        case .anthropic: return try await anthropic(system: system, user: user, image: image, maxTokens: maxTokens)
        }
    }

    /// Lists model ids from `GET /models` (works for Ollama, LM Studio, OpenAI-style APIs and Anthropic).
    public func listModels() async throws -> [String] {
        var req = URLRequest(url: config.baseURL.appendingPathComponent("models"))
        addAuth(&req)
        let (data, resp) = try await send(req)
        try check(resp, data)
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = obj["data"] as? [[String: Any]] else { throw AIError.badResponse(String(decoding: data, as: UTF8.self)) }
        return list.compactMap { $0["id"] as? String }
            .map { config.providerID == "gemini" && $0.hasPrefix("models/") ? String($0.dropFirst(7)) : $0 }
            .filter { !ProviderPreset.isNonChatModel($0) }
            .sorted()
    }

    // MARK: - Wire formats

    private func addAuth(_ req: inout URLRequest) {
        switch config.format {
        case .openAI:
            if !config.apiKey.isEmpty { req.setValue("Bearer \(config.apiKey)", forHTTPHeaderField: "Authorization") }
        case .anthropic:
            req.setValue(config.apiKey, forHTTPHeaderField: "x-api-key")
            req.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        }
    }

    private func post(_ path: String, body: [String: Any]) async throws -> [String: Any] {
        var req = URLRequest(url: config.baseURL.appendingPathComponent(path))
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        addAuth(&req)
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        var (data, resp) = try await send(req)
        // A short rate-limit / overload pause is retried once; long waits and "no quota" are reported.
        if let http = resp as? HTTPURLResponse, [429, 503].contains(http.statusCode),
           let wait = Self.retryDelay(http, data), wait <= 15 {
            try await Task.sleep(for: .seconds(wait))
            (data, resp) = try await send(req)
        }
        try check(resp, data)
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw AIError.badResponse(String(decoding: data, as: UTF8.self))
        }
        return obj
    }

    /// Seconds the server asks us to wait (Retry-After header or Gemini's "retryDelay": "7s").
    /// nil when it gives no hint or the quota is zero (waiting won't help).
    static func retryDelay(_ resp: HTTPURLResponse, _ data: Data) -> Double? {
        let body = String(decoding: data, as: UTF8.self)
        if body.contains("limit: 0") { return nil }
        if let h = resp.value(forHTTPHeaderField: "Retry-After"), let s = Double(h) { return s }
        guard let r = body.range(of: #""retryDelay":\s*"([0-9.]+)s""#, options: .regularExpression) else {
            return resp.statusCode == 503 ? 2 : nil
        }
        return Double(body[r].filter { $0.isNumber || $0 == "." })
    }

    /// Runs a request, turning transport failures into a message that says what went wrong.
    private func send(_ req: URLRequest) async throws -> (Data, URLResponse) {
        do {
            return try await session.data(for: req)
        } catch let e as URLError where e.code != .cancelled {
            throw AIError.network(e, host: req.url?.host ?? config.baseURL.absoluteString)
        }
    }

    private func check(_ resp: URLResponse, _ data: Data) throws {
        if let http = resp as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw AIError.http(http.statusCode, String(decoding: data, as: UTF8.self))
        }
    }

    private func openAI(system: String, user: String, image: Data?, maxTokens: Int) async throws -> String {
        var content: [[String: Any]] = [["type": "text", "text": user]]
        if let image {
            content.append(["type": "image_url",
                            "image_url": ["url": "data:image/jpeg;base64,\(image.base64EncodedString())"]])
        }
        var body: [String: Any] = [
            "model": config.model,
            "messages": [["role": "system", "content": system], ["role": "user", "content": content]],
            "temperature": 0.2,
            "max_tokens": maxTokens,
        ]
        if config.jsonMode { body["response_format"] = ["type": "json_object"] }
        // Thinking models (gemma4, qwen3, deepseek-r1, …) can spend the whole token budget reasoning
        // and return an empty answer. Edits don't need it: ask Ollama to skip thinking.
        if config.providerID == "ollama" { body["reasoning_effort"] = "none" }
        // Gemini 2.5+/3.x think by default and the thinking counts against max_tokens, so a 600-token
        // budget ended in a cut-off JSON (finish_reason "length"). Most of them refuse "none", but
        // all accept "low"; models that accept neither are retried without the switch below.
        if config.providerID == "gemini" { body["reasoning_effort"] = "low" }
        if config.isLocal { body["max_tokens"] = max(maxTokens * 4, 2048) } // free locally; room if it thinks anyway
        // Cloud models may think too (Gemini, Qwen3 on Groq, o-series…). max_tokens is only a cap –
        // a short answer costs the same – so leave room for the thinking plus the JSON.
        else { body["max_tokens"] = max(maxTokens * 4, 4096) }
        let obj: [String: Any]
        do {
            obj = try await post("chat/completions", body: body)
        } catch AIError.http(400, let msg) where body["reasoning_effort"] != nil
                    && (msg.lowercased().contains("think") || msg.lowercased().contains("reasoning")) {
            body["reasoning_effort"] = nil // server or model doesn't support the switch
            obj = try await post("chat/completions", body: body)
        }
        guard let choices = obj["choices"] as? [[String: Any]],
              let message = choices.first?["message"] as? [String: Any] else {
            throw AIError.badResponse("\(obj)")
        }
        let text = (message["content"] as? String) ?? ""
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let reasoning = (message["reasoning"] as? String) ?? (message["reasoning_content"] as? String) ?? ""
            // A JSON answer sometimes ends up only in the reasoning; use it if there is one.
            if reasoning.contains("{") { return reasoning }
            throw AIError.emptyReply(truncated: choices.first?["finish_reason"] as? String == "length",
                                     thinking: !reasoning.isEmpty)
        }
        return text
    }

    private func anthropic(system: String, user: String, image: Data?, maxTokens: Int) async throws -> String {
        var content: [[String: Any]] = []
        if let image {
            content.append(["type": "image",
                            "source": ["type": "base64", "media_type": "image/jpeg", "data": image.base64EncodedString()]])
        }
        content.append(["type": "text", "text": user])
        let body: [String: Any] = [
            "model": config.model,
            "max_tokens": maxTokens,
            "system": system,
            "messages": [["role": "user", "content": content]],
        ]
        let obj = try await post("messages", body: body)
        guard let blocks = obj["content"] as? [[String: Any]] else { throw AIError.badResponse("\(obj)") }
        return blocks.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }.joined()
    }
}
