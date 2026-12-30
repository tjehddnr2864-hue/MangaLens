import Foundation

public enum APIRoute: String, Codable, CaseIterable, Sendable {
    case openai
    case claude
    case gemini

    public var displayName: String {
        switch self {
        case .openai: "OpenAI 호환"
        case .claude: "Claude 호환"
        case .gemini: "Gemini 호환"
        }
    }
}

public struct APIAuth: Codable, Equatable, Hashable, Sendable {
    public var name: String
    public var prefix: String

    public init(name: String, prefix: String) {
        self.name = name
        self.prefix = prefix
    }
}

public struct ProviderConfig: Codable, Identifiable, Equatable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var route: APIRoute
    public var url: String
    public var model: String
    public var auth: APIAuth
    public var extra: [String: String]

    public init(id: String, name: String, route: APIRoute, url: String, model: String, auth: APIAuth, extra: [String: String] = [:]) {
        self.id = id
        self.name = name
        self.route = route
        self.url = url
        self.model = model
        self.auth = auth
        self.extra = extra
    }

    public var modelsURL: URL? {
        guard var components = URLComponents(string: url) else { return nil }
        switch route {
        case .openai:
            if let range = components.path.range(of: #"/chat/completions/?$"#, options: .regularExpression) {
                let trailingSlash = components.path.hasSuffix("/") ? "/" : ""
                components.path.replaceSubrange(range, with: "/models" + trailingSlash)
            }
        case .claude:
            if let range = components.path.range(of: #"/messages/?$"#, options: .regularExpression) {
                components.path.replaceSubrange(range, with: "/models")
            }
            components.queryItems = [URLQueryItem(name: "limit", value: "1000")]
        case .gemini:
            components.queryItems = [URLQueryItem(name: "pageSize", value: "1000")]
        }
        return components.url
    }

    public func endpointURL(modelID: String, stream: Bool) -> URL? {
        guard route == .gemini else { return URL(string: url) }
        guard var components = URLComponents(string: url) else { return nil }
        let trimmed = components.path.hasSuffix("/") ? String(components.path.dropLast()) : components.path
        components.path = "\(trimmed)/\(modelID):\(stream ? "streamGenerateContent" : "generateContent")"
        if stream {
            components.queryItems = [URLQueryItem(name: "alt", value: "sse")]
        }
        return components.url
    }

    public var isOpenRouter: Bool {
        URL(string: url)?.host?.hasSuffix("openrouter.ai") == true
    }

    public func requestHeaders(apiKey: String) -> [String: String] {
        var headers = extra
        headers["Content-Type"] = "application/json"
        headers[auth.name] = auth.prefix + apiKey
        if route == .claude {
            headers["anthropic-version"] = "2023-06-01"
        }
        return headers
    }
}

/// 추천 번역 모델 정규식 모음 (Picker 렌더링 시 반복 컴파일 방지).
private enum ModelPatterns {
    static let uncensored = try! NSRegularExpression(pattern: #"uncensored|abliterated|unaligned|dealign|무검열"#, options: .caseInsensitive)
    static let gpt6Luna = try! NSRegularExpression(pattern: #"gpt[-_.\s]*6(?:[._-]\d+)?[-_.\s]*luna"#, options: .caseInsensitive)
    static let claudeHaiku55 = try! NSRegularExpression(pattern: #"claude[-_.\s]*(?:haiku[-_.\s]*5[._-]?5|5[._-]?5[-_.\s]*haiku)"#, options: .caseInsensitive)
    static let grok41Fast = try! NSRegularExpression(pattern: #"grok[-_.\s]*4[._-]?1[-_.\s]*fast"#, options: .caseInsensitive)
    static let gemini3Flash = try! NSRegularExpression(pattern: #"gemini[-_.\s]*3(?:[._-]\d+)?[-_.\s]*flash"#, options: .caseInsensitive)
    static let gemma4 = try! NSRegularExpression(pattern: #"gemma[-_.\s]*4(?:\b|[-_.\s])"#, options: .caseInsensitive)

    static func matches(_ regex: NSRegularExpression, in text: String) -> Bool {
        regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }
}

public struct CatalogModel: Codable, Identifiable, Equatable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var group: String
    public var vision: Bool?
    public var efforts: [String]?
    public var price: [Double]? // [inputPerMillionUSD, outputPerMillionUSD]

    public init(id: String, name: String, group: String = "기타", vision: Bool? = nil, efforts: [String]? = nil, price: [Double]? = nil) {
        self.id = id
        self.name = name
        self.group = group
        self.vision = vision
        self.efforts = efforts
        self.price = price
    }

    /// 비공식 API의 DeepSeek 무검열(uncensored / abliterated / dealign) 모델 여부.
    public var isUncensoredDeepSeek: Bool {
        let text = "\(id) \(name)"
        guard text.range(of: "deepseek", options: .caseInsensitive) != nil else { return false }
        return ModelPatterns.matches(ModelPatterns.uncensored, in: text)
    }

    /// 추천 번역 모델 라인업 순위(0~6). 해당하지 않으면 nil.
    public var recommendedRank: Int? {
        let text = "\(id) \(name)"
        if text.range(of: "deepseek", options: .caseInsensitive) != nil,
           text.range(of: "flash", options: .caseInsensitive) != nil {
            return ModelPatterns.matches(ModelPatterns.uncensored, in: text) ? 1 : 0
        }
        if ModelPatterns.matches(ModelPatterns.gpt6Luna, in: text) { return 2 }
        if ModelPatterns.matches(ModelPatterns.claudeHaiku55, in: text) { return 3 }
        if ModelPatterns.matches(ModelPatterns.grok41Fast, in: text) { return 4 }
        if ModelPatterns.matches(ModelPatterns.gemini3Flash, in: text) { return 5 }
        if ModelPatterns.matches(ModelPatterns.gemma4, in: text) { return 6 }
        return nil
    }

    /// 비공식 API의 여러 DeepSeek 무검열 버전이나 동명 모델을 구분할 수 있는 표시 이름.
    public func displayLabel(in catalog: [CatalogModel]) -> String {
        let cleanName = name.isEmpty ? id : name
        if cleanName.caseInsensitiveCompare(id) == .orderedSame { return cleanName }
        let dupCount = catalog.filter { ($0.name.isEmpty ? $0.id : $0.name).caseInsensitiveCompare(cleanName) == .orderedSame }.count
        guard isUncensoredDeepSeek || dupCount > 1 else { return cleanName }

        func baseLabel(for m: CatalogModel) -> String {
            let n = m.name.isEmpty ? m.id : m.name
            if n.caseInsensitiveCompare(m.id) == .orderedSame { return n }
            if let slash = m.id.firstIndex(of: "/") {
                let prefix = String(m.id[..<slash])
                if !prefix.isEmpty && (m.isUncensoredDeepSeek || n.range(of: prefix, options: .caseInsensitive) == nil) {
                    return "[\(prefix)] \(n)"
                }
            }
            return n
        }
        let label = baseLabel(for: self)
        let sameLabelCount = catalog.filter { baseLabel(for: $0).caseInsensitiveCompare(label) == .orderedSame }.count
        return sameLabelCount > 1 ? "\(label) (\(id))" : label
    }

    /// 카탈로그를 (추천 모델, 나머지 모델)로 나눈다.
    public static func partitioned(_ catalog: [CatalogModel]) -> (recommended: [CatalogModel], others: [CatalogModel]) {
        let rec = catalog
            .filter { $0.recommendedRank != nil }
            .sorted { a, b in
                let ra = a.recommendedRank ?? Int.max
                let rb = b.recommendedRank ?? Int.max
                if ra != rb { return ra < rb }
                return a.displayLabel(in: catalog).localizedStandardCompare(b.displayLabel(in: catalog)) == .orderedAscending
            }
        let recIDs = Set(rec.map(\.id))
        let others = catalog.filter { !recIDs.contains($0.id) }
        return (rec, others)
    }
}
