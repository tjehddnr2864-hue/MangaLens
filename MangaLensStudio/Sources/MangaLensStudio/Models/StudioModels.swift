import Foundation
import MangaCore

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
        let hasDeepSeek = text.range(of: "deepseek", options: .caseInsensitive) != nil
        let hasUncensored = text.range(of: #"uncensored|abliterated|unaligned|dealign|무검열"#, options: [.regularExpression, .caseInsensitive]) != nil
        return hasDeepSeek && hasUncensored
    }

    /// 추천 번역 모델 라인업 순위(0~6). 해당하지 않으면 nil.
    public var recommendedRank: Int? {
        let text = "\(id) \(name)"
        let hasDeepSeek = text.range(of: "deepseek", options: .caseInsensitive) != nil
        let hasFlash = text.range(of: "flash", options: .caseInsensitive) != nil
        if hasDeepSeek && hasFlash && !isUncensoredDeepSeek { return 0 } // DeepSeek Flash
        if hasDeepSeek && hasFlash && isUncensoredDeepSeek { return 1 }  // DeepSeek Flash Uncensored
        if text.range(of: #"gpt[-_.\s]*6(?:[._-]\d+)?[-_.\s]*luna"#, options: [.regularExpression, .caseInsensitive]) != nil { return 2 } // GPT 6-Luna
        if text.range(of: #"claude[-_.\s]*(?:haiku[-_.\s]*5[._-]?5|5[._-]?5[-_.\s]*haiku)"#, options: [.regularExpression, .caseInsensitive]) != nil { return 3 } // Claude Haiku 5.5
        if text.range(of: #"grok[-_.\s]*4[._-]?1[-_.\s]*fast"#, options: [.regularExpression, .caseInsensitive]) != nil { return 4 } // Grok 4.1-fast
        if text.range(of: #"gemini[-_.\s]*3(?:[._-]\d+)?[-_.\s]*flash"#, options: [.regularExpression, .caseInsensitive]) != nil { return 5 } // Gemini 3 Flash 라인업
        if text.range(of: #"gemma[-_.\s]*4(?:\b|[-_.\s])"#, options: [.regularExpression, .caseInsensitive]) != nil { return 6 } // Gemma 4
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

public enum OCRMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case device
    case hybrid
    case cloud

    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .device: "Apple OCR만 (추천)"
        case .hybrid: "Apple OCR + 클라우드"
        case .cloud: "모든 글자를 클라우드로"
        }
    }
}

public enum SourceLang: String, Codable, CaseIterable, Identifiable, Sendable {
    case japanese = "ja"
    case automatic = "auto"

    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .japanese: "일본어 고정"
        case .automatic: "자동 인식"
        }
    }
}

public enum TargetLanguage: String, Codable, CaseIterable, Identifiable, Sendable {
    case ko
    case en
    case ja
    case zh

    public var id: String { rawValue }
    public var code: String { rawValue }
    public var title: String {
        switch self {
        case .ko: "한국어 (ko)"
        case .en: "영어 (en)"
        case .ja: "일본어 (ja)"
        case .zh: "중국어 (zh)"
        }
    }
    public var promptName: String {
        switch self {
        case .ko: "Korean"
        case .en: "English"
        case .ja: "Japanese"
        case .zh: "Chinese"
        }
    }
}

public enum ExportFormat: String, Codable, CaseIterable, Identifiable, Sendable {
    case zip
    case cbz
    case pdf
    case folder

    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .zip: "ZIP (.zip)"
        case .cbz: "CBZ 만화책 (.cbz)"
        case .pdf: "PDF 문서 (.pdf)"
        case .folder: "이미지 폴더"
        }
    }
    public var fileExtension: String {
        switch self {
        case .zip: "zip"
        case .cbz: "cbz"
        case .pdf: "pdf"
        case .folder: ""
        }
    }
}

public struct GlossaryPreset: Identifiable, Codable, Equatable, Hashable, Sendable {
    public var id: UUID = UUID()
    public var name: String
    public var text: String

    public init(name: String, text: String) {
        self.name = name
        self.text = text
    }
}

public struct DailySpend: Codable, Equatable, Sendable {
    public var date: String
    public var usd: Double
    public var unknownCalls: Int

    public static func todayString(_ now: Date = Date()) -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: now)
    }

    public init(date: String = DailySpend.todayString(), usd: Double = 0, unknownCalls: Int = 0) {
        self.date = date
        self.usd = usd
        self.unknownCalls = unknownCalls
    }
}

public struct StudioSettings: Codable, Equatable, Sendable {
    public var translationProviderID: String = ""
    public var translationModelID: String = ""
    public var fallbackProviderID: String = ""
    public var fallbackModelID: String = "none"
    public var visionProviderID: String = ""
    public var visionModelID: String = ""
    public var ocrMode: OCRMode = .device
    public var sourceLanguage: SourceLang = .japanese
    public var targetLanguage: TargetLanguage = .ko
    public var exportFormat: ExportFormat = .zip
    public var dailyUsdLimit: Double = 0
    public var outputDirectoryPath: String = ""
    public var glossaryText: String = ""
    public var activeGlossaryID: UUID? = nil
    /// 병렬 처리 코어(독립 MangaCore 워커) 수. 0이면 기기 CPU/메모리에 맞춰 자동 선택.
    public var workerCores: Int = 0

    public init() {}

    public static var recommendedWorkerCores: Int {
        let memGB = Int((Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824).rounded())
        let cpu = ProcessInfo.processInfo.activeProcessorCount
        if memGB <= 8 { return 1 }
        return max(2, min(6, cpu / 2))
    }

    public var effectiveWorkerCores: Int {
        workerCores > 0 ? min(8, max(1, workerCores)) : Self.recommendedWorkerCores
    }
}

public enum JobStatus: String, Codable, Sendable {
    case queued
    case running
    case paused
    case completed
    case failed
    case cancelled

    public var label: String {
        switch self {
        case .queued: "대기 중"
        case .running: "번역 중"
        case .paused: "일시정지"
        case .completed: "완료"
        case .failed: "실패"
        case .cancelled: "취소됨"
        }
    }
}

public enum JobSourceKind: String, Codable, Sendable {
    case zip
    case images
}

public struct TranslationJob: Identifiable, Codable, Sendable {
    public var id: UUID = UUID()
    public var title: String
    public var sourceKind: JobSourceKind
    public var sourcePaths: [String]
    public var targetLanguage: TargetLanguage
    public var exportFormat: ExportFormat = .zip
    public var status: JobStatus = .queued
    public var completedPages: Int = 0
    public var totalPages: Int = 0
    public var failedPageIndices: [Int] = []
    public var inputTokens: Int = 0
    public var outputTokens: Int = 0
    public var reasoningTokens: Int = 0
    public var estimatedUsd: Double = 0
    public var outputZipPath: String?
    public var workID: UUID?
    public var errorMessage: String?
    public var createdAt: Date = Date()
    public var startedAt: Date?
    public var finishedAt: Date?

    public init(title: String, sourceKind: JobSourceKind, sourcePaths: [String], targetLanguage: TargetLanguage, exportFormat: ExportFormat = .zip) {
        self.title = title
        self.sourceKind = sourceKind
        self.sourcePaths = sourcePaths
        self.targetLanguage = targetLanguage
        self.exportFormat = exportFormat
    }

    public var elapsedSeconds: Double? {
        guard let startedAt else { return nil }
        let end = finishedAt ?? Date()
        return max(0, end.timeIntervalSince(startedAt))
    }

    public var etaSeconds: Double? {
        guard status == .running, completedPages > 0, totalPages > completedPages, let elapsed = elapsedSeconds else { return nil }
        let perPage = elapsed / Double(completedPages)
        return perPage * Double(totalPages - completedPages)
    }
}

public struct PageRecord: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID = UUID()
    public var index: Int
    public var fileName: String
    public var originalRelativePath: String
    public var translatedRelativePath: String
    public var translatedLines: Int
    public var failedLines: Int

    public init(index: Int, fileName: String, originalRelativePath: String, translatedRelativePath: String, translatedLines: Int, failedLines: Int) {
        self.index = index
        self.fileName = fileName
        self.originalRelativePath = originalRelativePath
        self.translatedRelativePath = translatedRelativePath
        self.translatedLines = translatedLines
        self.failedLines = failedLines
    }
}

public struct FavoriteFolder: Identifiable, Codable, Equatable, Hashable, Sendable {
    public var id: UUID = UUID()
    public var name: String
    public var createdAt: Date = Date()

    public init(name: String) {
        self.name = name
    }
}

public struct BookmarkFolder: Identifiable, Codable, Equatable, Hashable, Sendable {
    public var id: UUID = UUID()
    public var name: String
    public var createdAt: Date = Date()

    public init(name: String) {
        self.name = name
    }
}

public struct BookmarkItem: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID = UUID()
    public var pageIndex: Int
    public var note: String
    public var folderID: UUID? = nil
    public var createdAt: Date = Date()

    public init(pageIndex: Int, note: String = "", folderID: UUID? = nil) {
        self.pageIndex = pageIndex
        self.note = note
        self.folderID = folderID
    }
}

public struct WorkItem: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID = UUID()
    public var title: String
    public var targetLanguage: TargetLanguage
    public var directoryName: String
    public var outputZipPath: String?
    public var pages: [PageRecord]
    public var isFavorite: Bool = false
    public var favoriteFolderID: UUID? = nil
    public var tags: [String] = []
    public var bookmarks: [BookmarkItem] = []
    public var lastReadPageIndex: Int = 0
    public var createdAt: Date = Date()
    public var inputTokens: Int = 0
    public var outputTokens: Int = 0
    public var estimatedUsd: Double = 0

    public init(title: String, targetLanguage: TargetLanguage, directoryName: String, outputZipPath: String?, pages: [PageRecord], tags: [String] = [], inputTokens: Int = 0, outputTokens: Int = 0, estimatedUsd: Double = 0) {
        self.title = title
        self.targetLanguage = targetLanguage
        self.directoryName = directoryName
        self.outputZipPath = outputZipPath
        self.pages = pages
        self.tags = tags
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
        self.estimatedUsd = estimatedUsd
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, targetLanguage, directoryName, outputZipPath, pages, isFavorite, favoriteFolderID, tags, bookmarks, lastReadPageIndex, createdAt, inputTokens, outputTokens, estimatedUsd
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        title = try c.decode(String.self, forKey: .title)
        targetLanguage = try c.decodeIfPresent(TargetLanguage.self, forKey: .targetLanguage) ?? .ko
        directoryName = try c.decode(String.self, forKey: .directoryName)
        outputZipPath = try c.decodeIfPresent(String.self, forKey: .outputZipPath)
        pages = try c.decodeIfPresent([PageRecord].self, forKey: .pages) ?? []
        isFavorite = try c.decodeIfPresent(Bool.self, forKey: .isFavorite) ?? false
        favoriteFolderID = try c.decodeIfPresent(UUID.self, forKey: .favoriteFolderID)
        tags = try c.decodeIfPresent([String].self, forKey: .tags) ?? []
        bookmarks = try c.decodeIfPresent([BookmarkItem].self, forKey: .bookmarks) ?? []
        lastReadPageIndex = try c.decodeIfPresent(Int.self, forKey: .lastReadPageIndex) ?? 0
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        inputTokens = try c.decodeIfPresent(Int.self, forKey: .inputTokens) ?? 0
        outputTokens = try c.decodeIfPresent(Int.self, forKey: .outputTokens) ?? 0
        estimatedUsd = try c.decodeIfPresent(Double.self, forKey: .estimatedUsd) ?? 0
    }
}

public enum ViewerMode: String, CaseIterable, Identifiable, Sendable {
    case singlePage
    case doublePage
    case verticalScroll

    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .singlePage: "가로 1쪽"
        case .doublePage: "가로 2쪽"
        case .verticalScroll: "세로 스크롤"
        }
    }
}

public struct EditableBubble: Identifiable, Codable, Equatable, Sendable {
    public var id: String
    public var order: Int
    public var originalText: String
    public var translatedText: String
    public var textBox: Box
    public var erased: ErasedRegion?
    public var fontScale: Double = 1.0
    public var offsetX: Double = 0.0
    public var offsetY: Double = 0.0
    public var fontName: String = "AppleSDGothicNeo-SemiBold"
    public var isHidden: Bool = false
    public var forceDarkText: Bool? = nil

    public init(
        id: String,
        order: Int,
        originalText: String,
        translatedText: String,
        textBox: Box,
        erased: ErasedRegion?,
        fontScale: Double = 1.0,
        offsetX: Double = 0.0,
        offsetY: Double = 0.0,
        fontName: String = "AppleSDGothicNeo-SemiBold",
        isHidden: Bool = false,
        forceDarkText: Bool? = nil
    ) {
        self.id = id
        self.order = order
        self.originalText = originalText
        self.translatedText = translatedText
        self.textBox = textBox
        self.erased = erased
        self.fontScale = fontScale
        self.offsetX = offsetX
        self.offsetY = offsetY
        self.fontName = fontName
        self.isHidden = isHidden
        self.forceDarkText = forceDarkText
    }

    public static func == (lhs: EditableBubble, rhs: EditableBubble) -> Bool {
        lhs.id == rhs.id &&
        lhs.order == rhs.order &&
        lhs.originalText == rhs.originalText &&
        lhs.translatedText == rhs.translatedText &&
        lhs.textBox == rhs.textBox &&
        lhs.erased?.id == rhs.erased?.id &&
        lhs.erased?.patchBox == rhs.erased?.patchBox &&
        lhs.fontScale == rhs.fontScale &&
        lhs.offsetX == rhs.offsetX &&
        lhs.offsetY == rhs.offsetY &&
        lhs.fontName == rhs.fontName &&
        lhs.isHidden == rhs.isHidden &&
        lhs.forceDarkText == rhs.forceDarkText
    }
}

public struct PageLayerData: Codable, Equatable, Sendable {
    public var pageIndex: Int
    public var width: Int
    public var height: Int
    public var items: [EditableBubble]

    public init(pageIndex: Int, width: Int, height: Int, items: [EditableBubble]) {
        self.pageIndex = pageIndex
        self.width = width
        self.height = height
        self.items = items
    }
}
