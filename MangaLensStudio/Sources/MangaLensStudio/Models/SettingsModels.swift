import Foundation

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
