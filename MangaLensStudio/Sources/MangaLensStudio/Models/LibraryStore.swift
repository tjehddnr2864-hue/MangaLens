import Foundation

/// 앱 설정, 연결된 API 목록, 모델 카탈로그, 완료 작품(즐겨찾기·북마크 포함)을 로컬 JSON으로 저장한다.
@MainActor
public final class LibraryStore: ObservableObject {
    @Published public var providers: [ProviderConfig] = []
    @Published public var catalogs: [String: [CatalogModel]] = [:]
    @Published public var settings: StudioSettings = StudioSettings()
    @Published public var works: [WorkItem] = []
    @Published public var glossaries: [GlossaryPreset] = []
    @Published public var dailySpend: DailySpend = DailySpend()
    @Published public var favoriteFolders: [FavoriteFolder] = []
    @Published public var bookmarkFolders: [BookmarkFolder] = []
    @Published public var customTags: [String] = []
    /// 역식 편집 후 이미지가 다시 렌더링될 때 뷰어가 즉시 새로고침하도록 증가시키는 카운터.
    @Published public var renderRevision: Int = 0

    public let baseDirectory: URL
    public let worksDirectory: URL
    private let stateFileURL: URL

    private struct PersistedState: Codable {
        var providers: [ProviderConfig]
        var catalogs: [String: [CatalogModel]]
        var settings: StudioSettings
        var works: [WorkItem]
        var glossaries: [GlossaryPreset]?
        var dailySpend: DailySpend?
        var favoriteFolders: [FavoriteFolder]?
        var bookmarkFolders: [BookmarkFolder]?
        var customTags: [String]?
    }

    public init(baseDirectory: URL? = nil) {
        let root = baseDirectory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("MangaLensStudio", isDirectory: true)
        self.baseDirectory = root
        self.worksDirectory = root.appendingPathComponent("Works", isDirectory: true)
        self.stateFileURL = root.appendingPathComponent("state.json")
        try? FileManager.default.createDirectory(at: worksDirectory, withIntermediateDirectories: true)
        load()
    }

    public func load() {
        guard let data = try? Data(contentsOf: stateFileURL),
              let decoded = try? JSONDecoder().decode(PersistedState.self, from: data) else {
            return
        }
        providers = decoded.providers
        catalogs = decoded.catalogs
        settings = decoded.settings
        works = decoded.works
        glossaries = decoded.glossaries ?? []
        favoriteFolders = decoded.favoriteFolders ?? []
        bookmarkFolders = decoded.bookmarkFolders ?? []
        customTags = decoded.customTags ?? []
        if let savedSpend = decoded.dailySpend, savedSpend.date == DailySpend.todayString() {
            dailySpend = savedSpend
        } else {
            dailySpend = DailySpend()
        }
    }

    public func save() {
        let payload = PersistedState(
            providers: providers,
            catalogs: catalogs,
            settings: settings,
            works: works,
            glossaries: glossaries,
            dailySpend: dailySpend,
            favoriteFolders: favoriteFolders,
            bookmarkFolders: bookmarkFolders,
            customTags: customTags
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(payload) else { return }
        try? FileManager.default.createDirectory(at: baseDirectory, withIntermediateDirectories: true)
        try? data.write(to: stateFileURL, options: .atomic)
    }

    public func provider(for id: String) -> ProviderConfig? {
        providers.first { $0.id == id }
    }

    public func upsertProvider(_ provider: ProviderConfig, models: [CatalogModel]) {
        providers.removeAll { $0.id == provider.id }
        providers.append(provider)
        catalogs[provider.id] = models
        if settings.translationProviderID.isEmpty {
            settings.translationProviderID = provider.id
            settings.translationModelID = provider.model
        }
        if settings.visionProviderID.isEmpty {
            settings.visionProviderID = provider.id
            settings.visionModelID = provider.model
        }
        save()
    }

    public func removeProvider(id: String) {
        providers.removeAll { $0.id == id }
        catalogs.removeValue(forKey: id)
        if settings.translationProviderID == id {
            settings.translationProviderID = providers.first?.id ?? ""
            settings.translationModelID = providers.first?.model ?? ""
        }
        if settings.fallbackProviderID == id {
            settings.fallbackProviderID = ""
            settings.fallbackModelID = "none"
        }
        if settings.visionProviderID == id {
            settings.visionProviderID = providers.first?.id ?? ""
            settings.visionModelID = providers.first?.model ?? ""
        }
        save()
    }

    public func addWork(_ work: WorkItem) {
        works.insert(work, at: 0)
        save()
    }

    public func deleteWork(id: UUID) {
        if let work = works.first(where: { $0.id == id }) {
            let folder = worksDirectory.appendingPathComponent(work.directoryName, isDirectory: true)
            try? FileManager.default.removeItem(at: folder)
        }
        works.removeAll { $0.id == id }
        save()
    }

    public func toggleFavorite(workID: UUID) {
        guard let index = works.firstIndex(where: { $0.id == workID }) else { return }
        works[index].isFavorite.toggle()
        if !works[index].isFavorite {
            works[index].favoriteFolderID = nil
        }
        save()
    }

    public func setFavorite(workID: UUID, isFavorite: Bool, folderID: UUID? = nil) {
        guard let index = works.firstIndex(where: { $0.id == workID }) else { return }
        works[index].isFavorite = isFavorite
        works[index].favoriteFolderID = isFavorite ? folderID : nil
        save()
    }

    @discardableResult
    public func addFavoriteFolder(name: String) -> FavoriteFolder? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let existing = favoriteFolders.first(where: { $0.name == trimmed }) { return existing }
        let folder = FavoriteFolder(name: trimmed)
        favoriteFolders.append(folder)
        save()
        return folder
    }

    public func renameFavoriteFolder(id: UUID, name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let idx = favoriteFolders.firstIndex(where: { $0.id == id }) else { return }
        favoriteFolders[idx].name = trimmed
        save()
    }

    public func deleteFavoriteFolder(id: UUID) {
        favoriteFolders.removeAll { $0.id == id }
        for i in works.indices where works[i].favoriteFolderID == id {
            works[i].favoriteFolderID = nil
        }
        save()
    }

    public func favoriteFolderName(for id: UUID?) -> String {
        guard let id, let folder = favoriteFolders.first(where: { $0.id == id }) else { return "미분류" }
        return folder.name
    }

    public func toggleBookmark(workID: UUID, pageIndex: Int, note: String = "", folderID: UUID? = nil) {
        guard let index = works.firstIndex(where: { $0.id == workID }) else { return }
        if let existing = works[index].bookmarks.firstIndex(where: { $0.pageIndex == pageIndex }) {
            works[index].bookmarks.remove(at: existing)
        } else {
            works[index].bookmarks.append(BookmarkItem(pageIndex: pageIndex, note: note, folderID: folderID))
            works[index].bookmarks.sort { $0.pageIndex < $1.pageIndex }
        }
        save()
    }

    public func saveBookmark(workID: UUID, pageIndex: Int, note: String, folderID: UUID?) {
        guard let index = works.firstIndex(where: { $0.id == workID }) else { return }
        if let existing = works[index].bookmarks.firstIndex(where: { $0.pageIndex == pageIndex }) {
            works[index].bookmarks[existing].note = note
            works[index].bookmarks[existing].folderID = folderID
        } else {
            works[index].bookmarks.append(BookmarkItem(pageIndex: pageIndex, note: note, folderID: folderID))
            works[index].bookmarks.sort { $0.pageIndex < $1.pageIndex }
        }
        save()
    }

    public func moveBookmark(workID: UUID, bookmarkID: UUID, to folderID: UUID?) {
        guard let wi = works.firstIndex(where: { $0.id == workID }),
              let bi = works[wi].bookmarks.firstIndex(where: { $0.id == bookmarkID }) else { return }
        works[wi].bookmarks[bi].folderID = folderID
        save()
    }

    @discardableResult
    public func addBookmarkFolder(name: String) -> BookmarkFolder? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let existing = bookmarkFolders.first(where: { $0.name == trimmed }) { return existing }
        let folder = BookmarkFolder(name: trimmed)
        bookmarkFolders.append(folder)
        save()
        return folder
    }

    public func renameBookmarkFolder(id: UUID, name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let idx = bookmarkFolders.firstIndex(where: { $0.id == id }) else { return }
        bookmarkFolders[idx].name = trimmed
        save()
    }

    public func deleteBookmarkFolder(id: UUID) {
        bookmarkFolders.removeAll { $0.id == id }
        for i in works.indices {
            for j in works[i].bookmarks.indices where works[i].bookmarks[j].folderID == id {
                works[i].bookmarks[j].folderID = nil
            }
        }
        save()
    }

    public func bookmarkFolderName(for id: UUID?) -> String {
        guard let id, let folder = bookmarkFolders.first(where: { $0.id == id }) else { return "미분류" }
        return folder.name
    }

    public func addTag(_ rawTag: String, to workID: UUID) {
        let cleaned = rawTag
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        guard !cleaned.isEmpty, let idx = works.firstIndex(where: { $0.id == workID }) else { return }
        if !works[idx].tags.contains(where: { $0.caseInsensitiveCompare(cleaned) == .orderedSame }) {
            works[idx].tags.append(cleaned)
        }
        let isBuiltIn = TagCatalog.builtIn.contains { $0.ko.caseInsensitiveCompare(cleaned) == .orderedSame }
        if !isBuiltIn && !customTags.contains(where: { $0.caseInsensitiveCompare(cleaned) == .orderedSame }) {
            customTags.append(cleaned)
        }
        save()
    }

    public func removeTag(_ tag: String, from workID: UUID) {
        guard let idx = works.firstIndex(where: { $0.id == workID }) else { return }
        works[idx].tags.removeAll { $0 == tag }
        save()
    }

    public func tagSuggestions(matching query: String, for work: WorkItem) -> [TagSuggestion] {
        let usedAcrossWorks = Set(works.flatMap(\.tags))
        let mergedCustom = Array(Set(customTags).union(usedAcrossWorks)).sorted()
        return TagCatalog.suggestions(matching: query, customTags: mergedCustom, excluding: work.tags)
    }

    public func updateBookmarkNote(workID: UUID, bookmarkID: UUID, note: String) {
        guard let wi = works.firstIndex(where: { $0.id == workID }),
              let bi = works[wi].bookmarks.firstIndex(where: { $0.id == bookmarkID }) else { return }
        works[wi].bookmarks[bi].note = note
        save()
    }

    public func removeBookmark(workID: UUID, bookmarkID: UUID) {
        guard let wi = works.firstIndex(where: { $0.id == workID }) else { return }
        works[wi].bookmarks.removeAll { $0.id == bookmarkID }
        save()
    }

    public func updateLastRead(workID: UUID, pageIndex: Int) {
        guard let index = works.firstIndex(where: { $0.id == workID }) else { return }
        guard works[index].lastReadPageIndex != pageIndex else { return }
        works[index].lastReadPageIndex = pageIndex
        save()
    }

    public func imageURL(for work: WorkItem, page: PageRecord, original: Bool = false) -> URL {
        let relative = original ? page.originalRelativePath : page.translatedRelativePath
        return worksDirectory
            .appendingPathComponent(work.directoryName, isDirectory: true)
            .appendingPathComponent(relative)
    }

    public func layerURL(for work: WorkItem, pageIndex: Int) -> URL {
        worksDirectory
            .appendingPathComponent(work.directoryName, isDirectory: true)
            .appendingPathComponent("layers", isDirectory: true)
            .appendingPathComponent(String(format: "%04d.json", pageIndex + 1))
    }

    public func loadLayer(for work: WorkItem, pageIndex: Int) -> PageLayerData? {
        let url = layerURL(for: work, pageIndex: pageIndex)
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(PageLayerData.self, from: data)
    }

    public func saveLayer(_ layer: PageLayerData, for work: WorkItem) throws {
        let url = layerURL(for: work, pageIndex: layer.pageIndex)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(layer)
        try data.write(to: url, options: .atomic)
    }

    public func bumpRenderRevision() {
        renderRevision += 1
    }

    public func recordSpend(usd: Double?, now: Date = Date()) {
        let today = DailySpend.todayString(now)
        if dailySpend.date != today {
            dailySpend = DailySpend(date: today)
        }
        if let usd {
            dailySpend.usd += usd
        } else {
            dailySpend.unknownCalls += 1
        }
        save()
    }

    public func isWithinDailyLimit(now: Date = Date()) -> Bool {
        guard settings.dailyUsdLimit > 0 else { return true }
        let today = DailySpend.todayString(now)
        if dailySpend.date != today { return true }
        return dailySpend.usd < settings.dailyUsdLimit
    }

    public var activeGlossaryText: String {
        if let id = settings.activeGlossaryID, let preset = glossaries.first(where: { $0.id == id }) {
            return preset.text
        }
        return settings.glossaryText
    }

    public func upsertGlossary(_ preset: GlossaryPreset) {
        if let idx = glossaries.firstIndex(where: { $0.id == preset.id }) {
            glossaries[idx] = preset
        } else {
            glossaries.append(preset)
        }
        save()
    }

    public func removeGlossary(id: UUID) {
        glossaries.removeAll { $0.id == id }
        if settings.activeGlossaryID == id {
            settings.activeGlossaryID = nil
        }
        save()
    }

    public var defaultOutputDirectory: URL {
        if !settings.outputDirectoryPath.isEmpty {
            return URL(fileURLWithPath: settings.outputDirectoryPath, isDirectory: true)
        }
        let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser
        return downloads.appendingPathComponent("MangaLensStudio_Output", isDirectory: true)
    }
}
