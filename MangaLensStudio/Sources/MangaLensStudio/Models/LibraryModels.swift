import Foundation
import MangaCore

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
