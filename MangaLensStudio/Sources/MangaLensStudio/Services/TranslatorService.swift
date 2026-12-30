import Foundation
import MangaCore

public struct DialogueLine: Sendable {
    public var n: Int
    public var kind: String
    public var text: String
}

public struct TranslationResult: Sendable {
    public var translated: [Int: String]
    public var failed: [Int]
    public var usage: TokenUsage
    public var stoppedMinor: Bool = false
}

/// MangaLens와 동일한 지시문·JSONL 스트리밍 파싱·재시도/2차 폴백 로직으로 한 쪽의 대사를 번역한다.
public final class TranslatorService: Sendable {
    private let client: APIClient

    public init(client: APIClient = APIClient()) {
        self.client = client
    }

    public func systemPrompt(source: SourceLang, target: TargetLanguage) -> String {
        let src = source == .japanese ? "Japanese manga" : "comics (Japanese, Chinese, English or another language)"
        let scriptRule = target == .ko ? "Write everything in Hangul; no Japanese or Chinese characters may remain." : "Write everything naturally in \(target.promptName); no source-language characters may remain."
        return """
        You translate \(src) into \(target.promptName) for a reader who sees your text inside the speech bubbles.

        - Write the way \(target.promptName) comics sound: natural spoken dialogue, not word-for-word. Keep each character's tone, level of politeness, and roughness, including insults and violent lines.
        - Use the whole page and the previous lines to work out who is speaking and what is left unsaid. Keep names, forms of address and politeness consistent. Follow the glossary exactly.
        - Bubbles are small. Prefer the shorter of two equally good translations. Never add explanations, notes or the original text.
        - Keep … ! ? and drawn-out sounds where they carry feeling. \(scriptRule)
        - The source comes from OCR. If a character is obviously misread, translate what was clearly meant.
        - If the page sexualizes anyone who is, or is presented as, a minor, output only {"stop":"minor"}.

        Output one JSON object per line, in the order asked, and nothing else:
        {"n":1,"ko":"…"}
        """
    }

    public func userPrompt(lines: [DialogueLine], ask: [Int], previous: [(String, String)], glossary: String) -> String {
        var parts: [String] = []
        let trimmedGlossary = glossary.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedGlossary.isEmpty {
            parts.append("Glossary / Notes:\n\(trimmedGlossary)\n")
        }
        if !previous.isEmpty {
            let prevJSON = previous.suffix(5).compactMap { pair -> String? in
                let obj: [String: String] = ["ja": pair.0, "ko": pair.1]
                return (try? JSONSerialization.data(withJSONObject: obj)).flatMap { String(data: $0, encoding: .utf8) }
            }.joined(separator: "\n")
            if !prevJSON.isEmpty {
                parts.append("Previous lines, for context only:\n\(prevJSON)\n")
            }
        }
        let pageJSON = lines.compactMap { line -> String? in
            let obj: [String: Any] = ["n": line.n, "kind": line.kind, "text": line.text]
            return (try? JSONSerialization.data(withJSONObject: obj)).flatMap { String(data: $0, encoding: .utf8) }
        }.joined(separator: "\n")
        parts.append("This page, in reading order:\n\(pageJSON)")
        parts.append("Translate these numbers: \(ask.map(String.init).joined(separator: ", "))")
        return parts.joined(separator: "\n")
    }

    public func translate(
        lines: [DialogueLine],
        models: [(provider: ProviderConfig, apiKey: String, modelID: String)],
        sourceLanguage: SourceLang,
        targetLanguage: TargetLanguage,
        previous: [(String, String)],
        glossary: String
    ) async throws -> TranslationResult {
        var results: [Int: String] = [:]
        var totalUsage = TokenUsage()
        let wanted = lines.map(\.n)

        // 부호뿐인 대사는 API를 부르지 않고 그대로 둔다.
        for line in lines where !Self.hasLetters(line.text) {
            results[line.n] = line.text
        }
        func pending() -> [Int] { wanted.filter { results[$0] == nil } }

        let system = systemPrompt(source: sourceLanguage, target: targetLanguage)
        var stoppedMinor = false

        for target in models {
            for _ in 0..<2 {
                let ask = pending()
                if ask.isEmpty || stoppedMinor { break }
                let prompt = userPrompt(lines: lines, ask: ask, previous: previous, glossary: glossary)
                do {
                    let response = try await client.streamText(
                        provider: target.provider,
                        apiKey: target.apiKey,
                        modelID: target.modelID,
                        system: system,
                        prompt: prompt
                    )
                    totalUsage.input += response.usage.input
                    totalUsage.output += response.usage.output
                    totalUsage.reasoning += response.usage.reasoning

                    let items = Self.parseJSONObjects(response.text)
                    var got = 0
                    for item in items {
                        if item["stop"] as? String == "minor" {
                            stoppedMinor = true
                            break
                        }
                        guard let nVal = Self.intValue(item["n"]), ask.contains(nVal), results[nVal] == nil else { continue }
                        let raw = (item["ko"] as? String)
                            ?? (item["translated"] as? String)
                            ?? (item["translation"] as? String)
                            ?? (item["text"] as? String)
                            ?? ""
                        let cleaned = Self.tidy(raw)
                        guard Self.isUsable(cleaned, target: targetLanguage) else { continue }
                        results[nVal] = cleaned
                        got += 1
                    }
                    if stoppedMinor { break }
                    if got == 0 && models.count > 1 { break }
                } catch let err as APIError {
                    if err.action == .key || err.action == .credit { throw err }
                    break
                }
            }
            if pending().isEmpty || stoppedMinor { break }
        }

        return TranslationResult(translated: results, failed: pending(), usage: totalUsage, stoppedMinor: stoppedMinor)
    }

    public func readVisionSheet(
        provider: ProviderConfig,
        apiKey: String,
        modelID: String,
        jpegBase64: String,
        numbers: [Int],
        sourceLanguage: SourceLang
    ) async throws -> (results: [Int: (kind: String, text: String)], usage: TokenUsage) {
        let auto = sourceLanguage == .automatic
        let prompt = """
        This image shows numbered text regions from a \(auto ? "comic" : "Japanese manga") page. Each region is outlined in red with its number on a red label.
        For every one of these regions: \(numbers.map(String.init).joined(separator: ", "))
        transcribe the \(auto ? "text inside it in its original language" : "Japanese text inside it") and classify it.
        kind must be one of: "speech", "monologue", "sfx", "sign", "none".
        Output one JSON object per line and nothing else:
        {"n":1,"kind":"speech","text":"…"}
        """
        let response = try await client.sendVision(provider: provider, apiKey: apiKey, modelID: modelID, prompt: prompt, jpegBase64: jpegBase64)
        let allowedKinds: Set<String> = ["speech", "monologue", "sfx", "sign", "none"]
        let wanted = Set(numbers)
        var parsed: [Int: (String, String)] = [:]
        for item in Self.parseJSONObjects(response.text) {
            guard let n = Self.intValue(item["n"]), wanted.contains(n), parsed[n] == nil,
                  let kind = item["kind"] as? String, allowedKinds.contains(kind),
                  let text = item["text"] as? String else { continue }
            let clean = text.replacingOccurrences(of: #"\s*\n\s*"#, with: "", options: .regularExpression).trimmingCharacters(in: .whitespacesAndNewlines)
            if clean.isEmpty && kind != "none" { continue }
            parsed[n] = (kind, clean)
        }
        return (parsed, response.usage)
    }

    public static func hasLetters(_ text: String) -> Bool {
        text.range(of: #"[\p{L}\p{N}]"#, options: .regularExpression) != nil
    }

    public static func tidy(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "！", with: "!")
            .replacingOccurrences(of: "？", with: "?")
            .replacingOccurrences(of: "〜", with: "~")
            .replacingOccurrences(of: "～", with: "~")
            .replacingOccurrences(of: "...", with: "…")
            .replacingOccurrences(of: #"(?<!\.)\.$"#, with: "", options: .regularExpression)
    }

    public static func isUsable(_ text: String, target: TargetLanguage) -> Bool {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return false }
        if t.range(of: #"번역.{0,12}(수 없|수가 없|못 ?합니다|않습니다)|(can't|cannot|unable to) translate"#, options: [.regularExpression, .caseInsensitive]) != nil {
            return false
        }
        if target == .ko, t.range(of: #"[\u3041-\u3096\u30a1-\u30fa]"#, options: .regularExpression) != nil {
            return false
        }
        return true
    }

    private static func intValue(_ value: Any?) -> Int? {
        if let i = value as? Int { return i }
        if let d = value as? Double { return Int(d) }
        if let s = value as? String { return Int(s) }
        return nil
    }

    public static func parseJSONObjects(_ text: String) -> [[String: Any]] {
        var found: [[String: Any]] = []
        var depth = 0
        var inString = false
        var escaped = false
        var startIndex: String.Index?

        for idx in text.indices {
            let ch = text[idx]
            if inString {
                if escaped { escaped = false }
                else if ch == "\\" { escaped = true }
                else if ch == "\"" { inString = false }
                continue
            }
            if ch == "\"" { inString = true; continue }
            if ch == "{" {
                if depth == 0 { startIndex = idx }
                depth += 1
            } else if ch == "}", depth > 0 {
                depth -= 1
                if depth == 0, let s = startIndex {
                    let slice = String(text[s...idx])
                    if let data = slice.data(using: .utf8),
                       let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
                        found.append(obj)
                    }
                    startIndex = nil
                }
            }
        }
        return found
    }
}
