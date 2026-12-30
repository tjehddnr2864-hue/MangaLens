import Foundation

public struct CodeParseError: LocalizedError {
    public let message: String
    public var errorDescription: String? { message }
    public init(_ message: String) { self.message = message }
}

public struct ParsedCodeResult: Equatable, Sendable {
    public var spec: ProviderConfig
    public var key: String?
}

/// cURL, Python, JavaScript 요청 코드를 실행하지 않고 텍스트로 파싱해 ProviderConfig와 키를 추출한다.
public enum CustomCodeParser {
    private static let authRegex = try! NSRegularExpression(pattern: #"^(authorization|x-api-key|api-key|apikey|x-goog-api-key|x-api-token|x-auth-token)$"#, options: .caseInsensitive)
    private static let skipRegex = try! NSRegularExpression(pattern: #"^(content-type|content-length|accept.*|user-agent|referer|http-referer|origin|host|cookie|connection|x-title|anthropic-version|anthropic-dangerous.*)$|key|token|secret|auth"#, options: .caseInsensitive)
    private static let placeholderRegex = try! NSRegularExpression(pattern: #"your|xxx|\.\.\.|…|[<>$*{}]|api[_-]?key|replace|example|여기|입력"#, options: .caseInsensitive)
    private static let blank = "\u{0001}"

    private static func matches(_ regex: NSRegularExpression, _ text: String) -> Bool {
        regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    private static func isPlaceholder(_ text: String) -> Bool {
        text.contains(blank) || matches(placeholderRegex, text)
    }

    private static func idOf(_ url: String) -> String {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in url.utf8 {
            hash = (hash ^ UInt64(byte)) &* 0x100000001b3
        }
        return "custom-\(String(hash, radix: 36))"
    }

    public static func parse(_ source: String) throws -> ParsedCodeResult {
        let trimmed = source.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw CodeParseError("업체에서 받은 요청 코드를 붙여 넣어 주세요.") }
        guard trimmed.count <= 30_000 else { throw CodeParseError("코드가 너무 깁니다. 요청 예제 하나만 붙여 넣어 주세요.") }

        var code = source
            .replacingOccurrences(of: "“", with: "\"")
            .replacingOccurrences(of: "”", with: "\"")
            .replacingOccurrences(of: "‘", with: "'")
            .replacingOccurrences(of: "’", with: "'")
            .replacingOccurrences(of: #"\\\r?\n"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: "\\\"", with: "\"")

        // 변수에 담긴 base URL 치환
        let varRegex = try! NSRegularExpression(pattern: #"([A-Za-z_]\w*)["']?\s*[:=]\s*["'`]?(https?://[^"'`\s,;)]+)"#)
        for match in varRegex.matches(in: code, range: NSRange(code.startIndex..., in: code)) {
            guard let nameRange = Range(match.range(at: 1), in: code),
                  let urlRange = Range(match.range(at: 2), in: code) else { continue }
            let name = String(code[nameRange])
            let base = String(code[urlRange]).replacingOccurrences(of: #"/+$"#, with: "", options: .regularExpression)
            code = code
                .replacingOccurrences(of: "${\(name)}", with: base)
                .replacingOccurrences(of: "{\(name)}", with: base)
                .replacingOccurrences(of: #"\$\#(name)\b"#, with: base, options: .regularExpression)
                .replacingOccurrences(of: #"\b\#(name)\s*\+\s*["'`]"#, with: "\"\(base)", options: .regularExpression)
        }
        code = code
            .replacingOccurrences(of: #"\$\{[^}\n]*\}"#, with: blank, options: .regularExpression)
            .replacingOccurrences(of: #"\{[A-Za-z_][\w.]*(\[["']?\w+["']?\])?\}"#, with: blank, options: .regularExpression)

        let (route, url, inUrlModel) = try findEndpoint(in: code)
        let headers = findHeaders(in: code)
        let said = headers.first { name, _ in
            matches(authRegex, name) && !(route == .claude && name.lowercased() == "authorization" && headers.contains { $0.0.lowercased() == "x-api-key" })
        }

        let standard: (String, String) = switch route {
        case .openai: ("Authorization", "Bearer ")
        case .claude: ("x-api-key", "")
        case .gemini: ("x-goog-api-key", "")
        }

        let auth: APIAuth
        if let said {
            let prefixRegex = try! NSRegularExpression(pattern: #"^(Bearer|Token|Key|Api-Key)\s"#, options: .caseInsensitive)
            if let m = prefixRegex.firstMatch(in: said.1, range: NSRange(said.1.startIndex..., in: said.1)),
               let r = Range(m.range(at: 1), in: said.1) {
                auth = APIAuth(name: said.0, prefix: "\(said.1[r]) ")
            } else {
                auth = APIAuth(name: said.0, prefix: "")
            }
        } else {
            auth = APIAuth(name: standard.0, prefix: standard.1)
        }

        var candidates: [String] = []
        if let said {
            candidates.append(String(said.1.dropFirst(auth.prefix.count)))
        }
        let keyAssignRegex = try! NSRegularExpression(pattern: #"(?:api[_-]?key|token)\w*["']?\s*[:=]\s*["'`]([^"'`\s]{16,})["'`]"#, options: .caseInsensitive)
        if let m = keyAssignRegex.firstMatch(in: code, range: NSRange(code.startIndex..., in: code)),
           let r = Range(m.range(at: 1), in: code) {
            candidates.append(String(code[r]))
        }
        let literalKey = candidates
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { $0.count >= 16 && $0.range(of: #"^[\x21-\x7e]{16,}$"#, options: .regularExpression) != nil && !isPlaceholder($0) }

        let modelRegex = try! NSRegularExpression(pattern: #"\bmodel["']?\s*[:=]\s*["'`]([^"'`\s]+)["'`]"#)
        var parsedModel = inUrlModel ?? ""
        if parsedModel.isEmpty,
           let m = modelRegex.firstMatch(in: code, range: NSRange(code.startIndex..., in: code)),
           let r = Range(m.range(at: 1), in: code) {
            parsedModel = String(code[r])
        }
        if isPlaceholder(parsedModel) { parsedModel = "" }

        var extra: [String: String] = [:]
        for (name, value) in headers where !matches(authRegex, name) && !matches(skipRegex, name) && !isPlaceholder(value) {
            if extra.count < 8 { extra[name] = value }
        }

        let hostName = (url.host ?? "custom").replacingOccurrences(of: #"^(api|www)\."#, with: "", options: .regularExpression)
        let spec = ProviderConfig(
            id: idOf(url.absoluteString),
            name: String(hostName.prefix(60)),
            route: route,
            url: url.absoluteString,
            model: parsedModel,
            auth: auth,
            extra: extra
        )
        return ParsedCodeResult(spec: spec, key: literalKey)
    }

    private static func findEndpoint(in code: String) throws -> (APIRoute, URL, String?) {
        let urlRegex = try! NSRegularExpression(pattern: #"https?://[^\s"'`<>\\,;)]+"#)
        let rawURLs = urlRegex.matches(in: code, range: NSRange(code.startIndex..., in: code))
            .compactMap { Range($0.range, in: code).map { String(code[$0]) } }
            .filter { !$0.contains(blank) || $0.range(of: #":(stream)?generateContent"#, options: [.regularExpression, .caseInsensitive]) != nil }

        func cleanURL(_ text: String) throws -> URL {
            let replaced = text.replacingOccurrences(of: blank, with: "MODEL")
            guard var components = URLComponents(string: replaced),
                  let scheme = components.scheme?.lowercased(),
                  let host = components.host else {
                throw CodeParseError("코드에 있는 주소를 읽을 수 없습니다.")
            }
            let isLocal = host == "localhost" || host == "127.0.0.1"
            guard scheme == "https" || (scheme == "http" && isLocal) else {
                throw CodeParseError("https로 시작하는 주소가 필요합니다.")
            }
            guard components.user == nil && components.password == nil else {
                throw CodeParseError("주소에 인증 정보가 포함되어 있어 사용할 수 없습니다.")
            }
            guard (host.contains(".") || host == "localhost"),
                  host.range(of: #"(^|\.)example\.(com|org)$|^your[-_.]"#, options: [.regularExpression, .caseInsensitive]) == nil else {
                throw CodeParseError("주소가 예시로 적혀 있습니다. 실제 주소가 들어간 코드를 붙여 넣어 주세요.")
            }
            components.fragment = nil
            if let items = components.queryItems {
                let filtered = items.filter { $0.name.range(of: #"key|token|^alt$"#, options: [.regularExpression, .caseInsensitive]) == nil }
                components.queryItems = filtered.isEmpty ? nil : filtered
            }
            guard let url = components.url else { throw CodeParseError("주소를 구성할 수 없습니다.") }
            return url
        }

        let shapes: [(APIRoute, String, String?)] = [
            (.openai, #"/chat/completions/?$"#, nil),
            (.claude, #"/messages/?$"#, nil),
            (.gemini, #"/models/[^/]+:(stream)?generateContent$"#, nil),
            (.openai, #"/(responses|completions|embeddings|models)/?$"#, "/chat/completions"),
        ]

        for (route, pattern, swap) in shapes {
            for text in rawURLs {
                let url = try cleanURL(text)
                guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false),
                      components.path.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil else { continue }
                var inUrlModel: String?
                if route == .gemini {
                    if let m = try! NSRegularExpression(pattern: #"/models/([^/]+):"#).firstMatch(in: components.path, range: NSRange(components.path.startIndex..., in: components.path)),
                       let r = Range(m.range(at: 1), in: components.path) {
                        let decoded = String(components.path[r]).removingPercentEncoding
                        if decoded != "MODEL" { inUrlModel = decoded }
                    }
                    components.path = components.path.replacingOccurrences(of: #"/models/[^/]+$"#, with: "/models", options: .regularExpression)
                } else if let swap {
                    components.path = components.path.replacingOccurrences(of: pattern, with: swap, options: .regularExpression)
                }
                if let finalURL = components.url { return (route, finalURL, inUrlModel) }
            }
        }

        let isClaude = code.range(of: #"\bAnthropic\s*\(|from\s+anthropic|@anthropic-ai"#, options: .regularExpression) != nil
        let baseRegex = try! NSRegularExpression(pattern: #"(?:base_?url|api_?base|endpoint)\w*["']?\s*[:=]\s*["'`]?(https?://[^\s"'`<>\\,;)]+)"#, options: .caseInsensitive)
        var base: String?
        if let m = baseRegex.firstMatch(in: code, range: NSRange(code.startIndex..., in: code)),
           let r = Range(m.range(at: 1), in: code) {
            base = String(code[r])
        } else if isClaude {
            base = "https://api.anthropic.com"
        } else if code.range(of: #"\bOpenAI\s*\("#, options: .regularExpression) != nil {
            base = "https://api.openai.com/v1"
        }

        guard let base, !base.contains(blank) else {
            throw CodeParseError("코드에서 API 주소를 찾지 못했습니다. Chat Completions 요청 예제를 붙여 넣어 주세요.")
        }
        let url = try cleanURL(base)
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            throw CodeParseError("주소를 읽을 수 없습니다.")
        }
        let trimmedPath = components.path.replacingOccurrences(of: #"/+$"#, with: "", options: .regularExpression)
        if isClaude {
            let root = trimmedPath.replacingOccurrences(of: #"/v1$"#, with: "", options: .regularExpression)
            components.path = "\(root)/v1/messages"
        } else {
            components.path = "\(trimmedPath)/chat/completions"
        }
        guard let finalURL = components.url else { throw CodeParseError("주소를 만들 수 없습니다.") }
        return (isClaude ? .claude : .openai, finalURL, nil)
    }

    private static func findHeaders(in code: String) -> [(String, String)] {
        var found: [(String, String)] = []
        let curlHeader = try! NSRegularExpression(pattern: #"(?:-H|--header)\s*(["'])([A-Za-z][\w-]*)\s*:\s*(.*?)\1"#)
        for m in curlHeader.matches(in: code, range: NSRange(code.startIndex..., in: code)) {
            if let nr = Range(m.range(at: 2), in: code), let vr = Range(m.range(at: 3), in: code) {
                found.append((String(code[nr]), String(code[vr])))
            }
        }
        let dictBlock = try! NSRegularExpression(pattern: #"headers["']?\s*[:=]\s*(?:new\s+Headers\s*\(\s*)?\{([^{}]*)\}"#, options: .caseInsensitive)
        let kvString = try! NSRegularExpression(pattern: #"["']?([A-Za-z][\w-]*)["']?\s*:\s*(?:f)?(["'`])(.*?)\2"#)
        for block in dictBlock.matches(in: code, range: NSRange(code.startIndex..., in: code)) {
            guard let br = Range(block.range(at: 1), in: code) else { continue }
            let inside = String(code[br])
            for m in kvString.matches(in: inside, range: NSRange(inside.startIndex..., in: inside)) {
                if let nr = Range(m.range(at: 1), in: inside), let vr = Range(m.range(at: 3), in: inside) {
                    found.append((String(inside[nr]), String(inside[vr])))
                }
            }
        }
        return found
    }
}
