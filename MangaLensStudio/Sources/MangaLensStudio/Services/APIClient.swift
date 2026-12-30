import Foundation

public struct TokenUsage: Sendable {
    public var input: Int = 0
    public var output: Int = 0
    public var reasoning: Int = 0
}

public struct APIResponse: Sendable {
    public var text: String
    public var stop: String?
    public var model: String?
    public var usage: TokenUsage
}

public struct APIError: LocalizedError {
    public enum Action: String, Sendable { case key, credit, limit, model, wait, network }
    public let message: String
    public let status: Int
    public let action: Action
    public var errorDescription: String? { message }

    public init(_ message: String, status: Int = 0, action: Action = .model) {
        self.message = message
        self.status = status
        self.action = action
    }
}

/// OpenAI / Claude / Gemini 호환 API 요청, 모델 목록 조회, SSE 스트리밍, 추론 파라미터 폴백 및 성공 형식 캐시를 처리한다.
public final class APIClient: @unchecked Sendable {
    private let session: URLSession
    private let lock = NSLock()
    private var acceptedVariant: [String: Int] = [:]

    public init(session: URLSession = .shared) {
        self.session = session
    }

    public func listModels(provider: ProviderConfig, apiKey: String) async throws -> [CatalogModel] {
        guard let url = provider.modelsURL else { return [] }
        var req = URLRequest(url: url, timeoutInterval: 20)
        req.httpMethod = "GET"
        for (k, v) in provider.requestHeaders(apiKey: apiKey) where k != "Content-Type" {
            req.setValue(v, forHTTPHeaderField: k)
        }
        let (data, response) = try await session.data(for: req)
        try validateHTTP(response, data: data)
        return Self.parseCatalog(data: data)
    }

    public func streamText(
        provider: ProviderConfig,
        apiKey: String,
        modelID: String,
        system: String,
        prompt: String,
        maxTokens: Int = 4000,
        onChunk: @Sendable (String) -> Void = { _ in }
    ) async throws -> APIResponse {
        guard let url = provider.endpointURL(modelID: modelID, stream: true) else {
            throw APIError("API 주소를 만들 수 없습니다.", action: .model)
        }
        let bodies = buildTextBodies(provider: provider, modelID: modelID, system: system, prompt: prompt, maxTokens: maxTokens)
        let memoKey = "\(url.absoluteString) \(modelID) \(bodies.count)"
        let startIndex = min(lock.withLock { acceptedVariant[memoKey] ?? 0 }, max(0, bodies.count - 1))
        var lastError: Error?

        for index in startIndex..<bodies.count {
            let body = bodies[index]
            var req = URLRequest(url: url, timeoutInterval: 60)
            req.httpMethod = "POST"
            for (k, v) in provider.requestHeaders(apiKey: apiKey) {
                req.setValue(v, forHTTPHeaderField: k)
            }
            req.httpBody = try JSONSerialization.data(withJSONObject: body)

            do {
                let (bytes, response) = try await session.bytes(for: req)
                guard let http = response as? HTTPURLResponse else {
                    throw APIError("잘못된 HTTP 응답입니다.", action: .network)
                }
                if !(200...299).contains(http.statusCode) {
                    var errorData = Data()
                    for try await byte in bytes {
                        errorData.append(byte)
                        if errorData.count > 4096 { break }
                    }
                    let err = makeHTTPError(status: http.statusCode, data: errorData)
                    if (http.statusCode == 400 || http.statusCode == 422), err.action != .key, index + 1 < bodies.count {
                        lastError = err
                        continue
                    }
                    throw err
                }
                if index != startIndex || index > 0 {
                    lock.withLock { acceptedVariant[memoKey] = index }
                }
                return try await readSSE(route: provider.route, bytes: bytes, onChunk: onChunk)
            } catch let err as APIError {
                lastError = err
                if (err.status == 400 || err.status == 422), err.action != .key, index + 1 < bodies.count {
                    continue
                }
                throw err
            } catch {
                if Task.isCancelled { throw error }
                throw APIError("연결에 실패했습니다. (\(error.localizedDescription))", action: .network)
            }
        }
        throw lastError ?? APIError("요청에 실패했습니다.", action: .model)
    }

    public func sendVision(
        provider: ProviderConfig,
        apiKey: String,
        modelID: String,
        prompt: String,
        jpegBase64: String,
        maxTokens: Int = 4000
    ) async throws -> APIResponse {
        guard let url = provider.endpointURL(modelID: modelID, stream: false) else {
            throw APIError("Vision API 주소를 만들 수 없습니다.", action: .model)
        }
        let body: [String: Any]
        switch provider.route {
        case .gemini:
            body = [
                "contents": [[
                    "role": "user",
                    "parts": [
                        ["inlineData": ["mimeType": "image/jpeg", "data": jpegBase64]],
                        ["text": prompt],
                    ],
                ]],
                "generationConfig": ["maxOutputTokens": maxTokens],
            ]
        case .claude:
            body = [
                "model": modelID,
                "max_tokens": maxTokens,
                "messages": [[
                    "role": "user",
                    "content": [
                        ["type": "image", "source": ["type": "base64", "media_type": "image/jpeg", "data": jpegBase64]],
                        ["type": "text", "text": prompt],
                    ],
                ]],
            ]
        case .openai:
            body = [
                "model": modelID,
                "max_tokens": maxTokens,
                "messages": [[
                    "role": "user",
                    "content": [
                        ["type": "image_url", "image_url": ["url": "data:image/jpeg;base64,\(jpegBase64)"]],
                        ["type": "text", "text": prompt],
                    ],
                ]],
            ]
        }
        var req = URLRequest(url: url, timeoutInterval: 60)
        req.httpMethod = "POST"
        for (k, v) in provider.requestHeaders(apiKey: apiKey) {
            req.setValue(v, forHTTPHeaderField: k)
        }
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await session.data(for: req)
        try validateHTTP(response, data: data)
        return parseNonStreamResponse(route: provider.route, data: data)
    }

    private func buildTextBodies(provider: ProviderConfig, modelID: String, system: String, prompt: String, maxTokens: Int) -> [[String: Any]] {
        let user: [String: Any] = ["role": "user", "content": prompt]
        switch provider.route {
        case .gemini:
            let base: [String: Any] = [
                "systemInstruction": ["parts": [["text": system]]],
                "contents": [["role": "user", "parts": [["text": prompt]]]],
            ]
            let efforts: [[String: Any]] = modelID.hasPrefix("gemini-2.")
                ? [["thinkingBudget": 0], [:]]
                : [["thinkingLevel": "minimal"], ["thinkingLevel": "low"], [:]]
            return efforts.map { thinking in
                var gen: [String: Any] = ["maxOutputTokens": maxTokens]
                if !thinking.isEmpty { gen["thinkingConfig"] = thinking }
                var copy = base
                copy["generationConfig"] = gen
                return copy
            }
        case .claude:
            return [
                ["model": modelID, "max_tokens": maxTokens, "stream": true, "thinking": ["type": "disabled"], "system": system, "messages": [user]],
                ["model": modelID, "max_tokens": maxTokens, "stream": true, "system": system, "messages": [user]],
            ]
        case .openai:
            let messages: [[String: Any]] = [["role": "system", "content": system], user]
            let efforts: [String?] = ["none", "minimal", "low", nil]
            var list: [[String: Any]] = efforts.map { effort in
                var body: [String: Any] = [
                    "model": modelID,
                    "max_tokens": maxTokens,
                    "stream": true,
                    "stream_options": ["include_usage": true],
                    "messages": messages,
                ]
                if let effort {
                    if provider.isOpenRouter {
                        body["reasoning"] = ["effort": effort]
                    } else {
                        body["reasoning_effort"] = effort
                    }
                }
                return body
            }
            list.append(["model": modelID, "max_tokens": maxTokens, "stream": true, "messages": messages])
            list.append(["model": modelID, "max_completion_tokens": maxTokens, "stream": true, "messages": messages])
            return list
        }
    }

    private func readSSE(route: APIRoute, bytes: URLSession.AsyncBytes, onChunk: @Sendable (String) -> Void) async throws -> APIResponse {
        var fullText = ""
        var stop: String?
        var model: String?
        var usage = TokenUsage()

        for try await line in bytes.lines {
            try Task.checkCancellation()
            guard line.hasPrefix("data:") else { continue }
            let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
            if payload == "[DONE]" { break }
            guard let data = payload.data(using: .utf8),
                  let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { continue }

            if let errorObj = obj["error"] as? [String: Any] {
                let msg = errorObj["message"] as? String ?? "스트림 오류"
                throw APIError(msg, status: errorObj["status"] as? Int ?? 500, action: .model)
            }

            switch route {
            case .gemini:
                model = obj["modelVersion"] as? String ?? model
                if let candidates = obj["candidates"] as? [[String: Any]], let first = candidates.first {
                    stop = first["finishReason"] as? String ?? stop
                    if let content = first["content"] as? [String: Any], let parts = content["parts"] as? [[String: Any]] {
                        for part in parts where (part["thought"] as? Bool) != true {
                            if let text = part["text"] as? String, !text.isEmpty {
                                fullText += text
                                onChunk(text)
                            }
                        }
                    }
                }
                if let meta = obj["usageMetadata"] as? [String: Any] {
                    usage.input = meta["promptTokenCount"] as? Int ?? usage.input
                    let thoughts = meta["thoughtsTokenCount"] as? Int ?? 0
                    usage.reasoning = thoughts
                    usage.output = (meta["candidatesTokenCount"] as? Int ?? 0) + thoughts
                }
            case .claude:
                let type = obj["type"] as? String
                if type == "message_start", let msg = obj["message"] as? [String: Any] {
                    model = msg["model"] as? String ?? model
                    if let u = msg["usage"] as? [String: Any] { usage.input = u["input_tokens"] as? Int ?? usage.input }
                } else if type == "message_delta" {
                    if let delta = obj["delta"] as? [String: Any] { stop = delta["stop_reason"] as? String ?? stop }
                    if let u = obj["usage"] as? [String: Any] { usage.output = u["output_tokens"] as? Int ?? usage.output }
                } else if let delta = obj["delta"] as? [String: Any], delta["type"] as? String == "text_delta", let text = delta["text"] as? String {
                    fullText += text
                    onChunk(text)
                }
            case .openai:
                model = obj["model"] as? String ?? model
                if let choices = obj["choices"] as? [[String: Any]], let first = choices.first {
                    stop = first["finish_reason"] as? String ?? stop
                    if let delta = first["delta"] as? [String: Any], let text = delta["content"] as? String, !text.isEmpty {
                        fullText += text
                        onChunk(text)
                    }
                }
                if let u = obj["usage"] as? [String: Any] {
                    usage.input = u["prompt_tokens"] as? Int ?? usage.input
                    usage.output = u["completion_tokens"] as? Int ?? usage.output
                    if let details = u["completion_tokens_details"] as? [String: Any] {
                        usage.reasoning = details["reasoning_tokens"] as? Int ?? usage.reasoning
                    }
                }
            }
        }
        return APIResponse(text: fullText, stop: stop, model: model, usage: usage)
    }

    private func parseNonStreamResponse(route: APIRoute, data: Data) -> APIResponse {
        guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return APIResponse(text: "", stop: nil, model: nil, usage: TokenUsage())
        }
        var usage = TokenUsage()
        switch route {
        case .gemini:
            let first = (obj["candidates"] as? [[String: Any]])?.first
            let parts = (first?["content"] as? [String: Any])?["parts"] as? [[String: Any]] ?? []
            let text = parts.filter { ($0["thought"] as? Bool) != true }.compactMap { $0["text"] as? String }.joined()
            if let meta = obj["usageMetadata"] as? [String: Any] {
                let thoughts = meta["thoughtsTokenCount"] as? Int ?? 0
                usage = TokenUsage(input: meta["promptTokenCount"] as? Int ?? 0, output: (meta["candidatesTokenCount"] as? Int ?? 0) + thoughts, reasoning: thoughts)
            }
            return APIResponse(text: text, stop: first?["finishReason"] as? String, model: obj["modelVersion"] as? String, usage: usage)
        case .claude:
            let blocks = obj["content"] as? [[String: Any]] ?? []
            let text = blocks.filter { $0["type"] as? String == "text" }.compactMap { $0["text"] as? String }.joined()
            if let u = obj["usage"] as? [String: Any] {
                usage = TokenUsage(input: u["input_tokens"] as? Int ?? 0, output: u["output_tokens"] as? Int ?? 0, reasoning: 0)
            }
            return APIResponse(text: text, stop: obj["stop_reason"] as? String, model: obj["model"] as? String, usage: usage)
        case .openai:
            let first = (obj["choices"] as? [[String: Any]])?.first
            let text = (first?["message"] as? [String: Any])?["content"] as? String ?? ""
            if let u = obj["usage"] as? [String: Any] {
                let details = u["completion_tokens_details"] as? [String: Any]
                usage = TokenUsage(input: u["prompt_tokens"] as? Int ?? 0, output: u["completion_tokens"] as? Int ?? 0, reasoning: details?["reasoning_tokens"] as? Int ?? 0)
            }
            return APIResponse(text: text, stop: first?["finish_reason"] as? String, model: obj["model"] as? String, usage: usage)
        }
    }

    private func validateHTTP(_ response: URLResponse, data: Data) throws {
        guard let http = response as? HTTPURLResponse else {
            throw APIError("잘못된 서버 응답입니다.", action: .network)
        }
        guard (200...299).contains(http.statusCode) else {
            throw makeHTTPError(status: http.statusCode, data: data)
        }
    }

    private func makeHTTPError(status: Int, data: Data) -> APIError {
        let raw = String(data: data, encoding: .utf8) ?? ""
        var detail = raw
        if let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
            let err = (json["detail"] as? [String: Any]) ?? (json["error"] as? [String: Any])
            if let msg = err?["message"] as? String { detail = msg }
        }
        let clipped = String(detail.prefix(180))
        if status == 400 && clipped.range(of: "api key", options: .caseInsensitive) != nil {
            return APIError("API 키를 확인해 주세요. (\(clipped))", status: status, action: .key)
        }
        switch status {
        case 401: return APIError("API 키를 확인해 주세요. (\(clipped))", status: status, action: .key)
        case 402: return APIError("크레딧이 부족합니다. (\(clipped))", status: status, action: .credit)
        case 429: return APIError("요청이 너무 많습니다. (\(clipped))", status: status, action: .wait)
        default: return APIError("서버 오류 \(status) (\(clipped))", status: status, action: .model)
        }
    }

    private static let notChatRegex = try! NSRegularExpression(
        pattern: #"image|audio|tts|embed|live|robotics|computer-use|transcri|realtime|veo|imagen|lyria|aqa"#,
        options: .caseInsensitive
    )
    private static let nonChatTypeRegex = try! NSRegularExpression(
        pattern: #"embed|image|audio|video|speech|rerank|moderation|transcri"#,
        options: .caseInsensitive
    )

    public static func parseCatalog(data: Data) -> [CatalogModel] {
        guard let root = try? JSONSerialization.jsonObject(with: data) else { return [] }
        let rows: [Any]
        if let arr = root as? [Any] {
            rows = arr
        } else if let dict = root as? [String: Any] {
            if let d = dict["data"] as? [Any] { rows = d }
            else if let m = dict["models"] as? [Any] { rows = m }
            else if let d = dict["data"] as? [String: Any], let m = d["models"] as? [Any] { rows = m }
            else { rows = [] }
        } else {
            rows = []
        }

        var byID: [String: CatalogModel] = [:]

        for row in rows {
            let dict = row as? [String: Any]
            let rawID = (row as? String) ?? (dict?["id"] as? String) ?? (dict?["name"] as? String) ?? (dict?["model"] as? String) ?? ""
            let id = rawID.replacingOccurrences(of: #"^models/"#, with: "", options: .regularExpression)
            guard !id.isEmpty, notChatRegex.firstMatch(in: id, range: NSRange(id.startIndex..., in: id)) == nil else { continue }
            if let type = dict?["type"] as? String,
               nonChatTypeRegex.firstMatch(in: type, range: NSRange(type.startIndex..., in: type)) != nil {
                continue
            }
            let arch = dict?["architecture"] as? [String: Any]
            let takes = arch?["input_modalities"] as? [String]
            let gives = arch?["output_modalities"] as? [String]
            if let gives, !gives.contains("text") { continue }

            let group = id.contains("/") ? String(id.split(separator: "/").first ?? "기타") : (dict?["owned_by"] as? String ?? "기타")
            let name = (dict?["display_name"] as? String) ?? (dict?["displayName"] as? String) ?? (dict?["name"] as? String) ?? id
            let vision = takes.map { $0.contains("image") }

            var price: [Double]?
            if let pricing = dict?["pricing"] as? [String: Any] {
                let pIn = Double(String(describing: pricing["prompt"] ?? ""))
                let pOut = Double(String(describing: pricing["completion"] ?? ""))
                if let pIn, let pOut, pIn >= 0, pOut >= 0 {
                    let unit = pricing["unit"] as? String ?? ""
                    if unit.range(of: "million", options: .caseInsensitive) != nil {
                        price = [pIn, pOut]
                    } else if pIn < 0.001 && pOut < 0.001 {
                        price = [pIn * 1_000_000, pOut * 1_000_000]
                    }
                }
            }
            byID[id] = CatalogModel(id: id, name: name, group: group, vision: vision, price: price)
        }
        return byID.values.sorted { ($0.group, $0.name) < ($1.group, $1.name) }
    }
}
