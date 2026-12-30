import CoreGraphics
import Foundation
import MangaCore
import Testing
@testable import MangaLensStudio

@Test func parseCurlOpenAIAndGemini() throws {
    let openai = try CustomCodeParser.parse("""
    curl https://api.nano-gpt.com/api/v1/chat/completions \\
      -H "Authorization: Bearer $NANOGPT_API_KEY" \\
      -d '{"model":"arnict/deepseek-v4.1-flash-1214-uncensored"}'
    """)
    #expect(openai.spec.route == .openai)
    #expect(openai.spec.name == "nano-gpt.com")
    #expect(openai.spec.model == "arnict/deepseek-v4.1-flash-1214-uncensored")
    #expect(openai.key == nil)

    let gemini = try CustomCodeParser.parse("""
    curl "https://generativelanguage.googleapis.com/v1beta/models/gemini-3-flash-preview:generateContent?key=AIzaabcdefghijk0123456789"
    """)
    #expect(gemini.spec.route == .gemini)
    #expect(gemini.spec.model == "gemini-3-flash-preview")
    #expect(!gemini.spec.url.contains("AIza"))
}

@Test func zipOutputNamingAppendsTargetLanguage() {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ml-zip-test-\(UUID().uuidString)")
    let orig = URL(fileURLWithPath: "/tmp/MyManga_Vol01.zip")
    let ko = ZipHelper.outputZipURL(for: orig, language: .ko, in: dir)
    let en = ZipHelper.outputZipURL(for: orig, language: .en, in: dir)
    #expect(ko.lastPathComponent == "MyManga_Vol01_ko.zip")
    #expect(en.lastPathComponent == "MyManga_Vol01_en.zip")
}

@Test func jsonlParserExtractsMultipleLines() {
    let text = """
    ```json
    {"n":1,"ko":"안녕!"}
    {"n":2,"ko":"잘 지냈어?"}
    ```
    """
    let objects = TranslatorService.parseJSONObjects(text)
    #expect(objects.count == 2)
    #expect(objects[0]["ko"] as? String == "안녕!")
    #expect(objects[1]["ko"] as? String == "잘 지냈어?")
}

@Test @MainActor func libraryStoreFavoritesAndBookmarksPersist() {
    let tempRoot = FileManager.default.temporaryDirectory.appendingPathComponent("ml-store-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempRoot) }

    let store = LibraryStore(baseDirectory: tempRoot)
    let work = WorkItem(
        title: "테스트 작품",
        targetLanguage: .ko,
        directoryName: "w1",
        outputZipPath: nil,
        pages: [
            PageRecord(index: 0, fileName: "0001.png", originalRelativePath: "originals/1.png", translatedRelativePath: "translated/1.png", translatedLines: 3, failedLines: 0),
            PageRecord(index: 1, fileName: "0002.png", originalRelativePath: "originals/2.png", translatedRelativePath: "translated/2.png", translatedLines: 4, failedLines: 0),
        ]
    )
    store.addWork(work)
    store.toggleFavorite(workID: work.id)
    store.toggleBookmark(workID: work.id, pageIndex: 1, note: "명장면")
    store.updateLastRead(workID: work.id, pageIndex: 1)

    let reloaded = LibraryStore(baseDirectory: tempRoot)
    #expect(reloaded.works.count == 1)
    #expect(reloaded.works[0].isFavorite == true)
    #expect(reloaded.works[0].lastReadPageIndex == 1)
    #expect(reloaded.works[0].bookmarks.count == 1)
    #expect(reloaded.works[0].bookmarks[0].pageIndex == 1)
    #expect(reloaded.works[0].bookmarks[0].note == "명장면")
}

@Test func workerCoreSettingsClampingAndAuto() {
    var settings = StudioSettings()
    #expect(settings.workerCores == 0)
    #expect(settings.effectiveWorkerCores == StudioSettings.recommendedWorkerCores)
    settings.workerCores = 6
    #expect(settings.effectiveWorkerCores == 6)
    settings.workerCores = 99
    #expect(settings.effectiveWorkerCores == 8)
}

@Test func exportFormatNamingAndPDFCreation() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ml-export-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: dir) }

    #expect(ExportHelper.outputURL(title: "Vol 1", language: .ko, format: .zip, in: dir).lastPathComponent == "Vol 1_ko.zip")
    #expect(ExportHelper.outputURL(title: "Vol 1", language: .ko, format: .cbz, in: dir).lastPathComponent == "Vol 1_ko.cbz")
    #expect(ExportHelper.outputURL(title: "Vol 1", language: .en, format: .pdf, in: dir).lastPathComponent == "Vol 1_en.pdf")

    // 간단한 PNG 한 장으로 PDF 생성 검증
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let pngURL = dir.appendingPathComponent("0001.png")
    let pdfURL = dir.appendingPathComponent("out.pdf")
    let ctx = CGContext(data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let img = ctx.makeImage()!
    try PageComposer.saveImage(img, to: pngURL)
    try ExportHelper.createPDF(from: [pngURL], to: pdfURL)
    let data = try Data(contentsOf: pdfURL)
    #expect(String(decoding: data.prefix(5), as: UTF8.self) == "%PDF-")
}

@Test @MainActor func dailySpendLimitAndGlossaryPresets() {
    let tempRoot = FileManager.default.temporaryDirectory.appendingPathComponent("ml-phase2-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempRoot) }

    let store = LibraryStore(baseDirectory: tempRoot)
    store.settings.dailyUsdLimit = 0.05
    #expect(store.isWithinDailyLimit())
    store.recordSpend(usd: 0.03)
    #expect(store.isWithinDailyLimit())
    store.recordSpend(usd: 0.03)
    #expect(!store.isWithinDailyLimit())

    let preset = GlossaryPreset(name: "작품A", text: "田中 = 다나카")
    store.upsertGlossary(preset)
    store.settings.activeGlossaryID = preset.id
    store.save()

    let reloaded = LibraryStore(baseDirectory: tempRoot)
    #expect(reloaded.glossaries.count == 1)
    #expect(reloaded.activeGlossaryText == "田中 = 다나카")
}

@Test @MainActor func favoriteAndBookmarkFoldersPersistAndFallbackOnDelete() {
    let tempRoot = FileManager.default.temporaryDirectory.appendingPathComponent("ml-phase3-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempRoot) }

    let store = LibraryStore(baseDirectory: tempRoot)
    let work = WorkItem(
        title: "폴더 테스트 작품",
        targetLanguage: .ko,
        directoryName: "w-folder",
        outputZipPath: nil,
        pages: [
            PageRecord(index: 0, fileName: "0001.png", originalRelativePath: "originals/1.png", translatedRelativePath: "translated/1.png", translatedLines: 2, failedLines: 0),
        ]
    )
    store.addWork(work)

    let favFolder = store.addFavoriteFolder(name: "소장용")!
    store.setFavorite(workID: work.id, isFavorite: true, folderID: favFolder.id)

    let bmFolder = store.addBookmarkFolder(name: "명장면")!
    store.saveBookmark(workID: work.id, pageIndex: 0, note: "1쪽", folderID: bmFolder.id)

    let reloaded = LibraryStore(baseDirectory: tempRoot)
    #expect(reloaded.favoriteFolders.count == 1)
    #expect(reloaded.bookmarkFolders.count == 1)
    #expect(reloaded.works[0].isFavorite == true)
    #expect(reloaded.works[0].favoriteFolderID == favFolder.id)
    #expect(reloaded.works[0].bookmarks[0].folderID == bmFolder.id)

    reloaded.deleteFavoriteFolder(id: favFolder.id)
    reloaded.deleteBookmarkFolder(id: bmFolder.id)
    #expect(reloaded.works[0].isFavorite == true)
    #expect(reloaded.works[0].favoriteFolderID == nil)
    #expect(reloaded.works[0].bookmarks[0].folderID == nil)
}

@Test @MainActor func workTagsAutocompleteCustomAndSearch() {
    let tempRoot = FileManager.default.temporaryDirectory.appendingPathComponent("ml-tags-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempRoot) }

    let store = LibraryStore(baseDirectory: tempRoot)
    let work = WorkItem(
        title: "태그 테스트 작품",
        targetLanguage: .ko,
        directoryName: "w-tag",
        outputZipPath: nil,
        pages: []
    )
    store.addWork(work)

    // 한/영 자동완성 검증
    let koSuggest = store.tagSuggestions(matching: "판타", for: work)
    #expect(koSuggest.contains { $0.value == "판타지" && $0.alias == "fantasy" })
    let enSuggest = store.tagSuggestions(matching: "onesh", for: work)
    #expect(enSuggest.contains { $0.value == "단편" })

    // 내장 태그 + 직접 입력한 커스텀 태그 추가
    store.addTag("#판타지", to: work.id)
    store.addTag("내가만든태그", to: work.id)

    let reloaded = LibraryStore(baseDirectory: tempRoot)
    #expect(reloaded.works[0].tags == ["판타지", "내가만든태그"])
    #expect(reloaded.customTags.contains("내가만든태그"))

    // 태그 검색 (한글, #접두사, 영문 별칭, 커스텀 태그 모두 매칭)
    #expect(TagCatalog.workTags(reloaded.works[0].tags, matches: "#판타지"))
    #expect(TagCatalog.workTags(reloaded.works[0].tags, matches: "fantasy"))
    #expect(TagCatalog.workTags(reloaded.works[0].tags, matches: "내가만든"))
    #expect(!TagCatalog.workTags(reloaded.works[0].tags, matches: "호러"))
}

@Test @MainActor func layerDataPersistenceAndEditableBubbleComposition() throws {
    let tempRoot = FileManager.default.temporaryDirectory.appendingPathComponent("ml-phase4-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempRoot) }

    let store = LibraryStore(baseDirectory: tempRoot)
    let work = WorkItem(title: "편집 테스트", targetLanguage: .ko, directoryName: "w-edit", outputZipPath: nil, pages: [])
    store.addWork(work)

    let bubble1 = EditableBubble(
        id: "r01", order: 1, originalText: "おはよう", translatedText: "좋은 아침!",
        textBox: Box(0.1, 0.1, 0.5, 0.3), erased: nil, fontScale: 1.2, offsetX: 0.02, offsetY: -0.01
    )
    let bubble2 = EditableBubble(
        id: "r02", order: 2, originalText: "ドン", translatedText: "쿵",
        textBox: Box(0.5, 0.5, 0.8, 0.7), erased: nil, isHidden: true
    )
    let layer = PageLayerData(pageIndex: 0, width: 200, height: 200, items: [bubble1, bubble2])
    try store.saveLayer(layer, for: work)

    let loaded = store.loadLayer(for: work, pageIndex: 0)
    #expect(loaded == layer)

    let ctx = CGContext(data: nil, width: 200, height: 200, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let orig = ctx.makeImage()!
    let composed = try PageComposer.compose(original: orig, items: loaded!.items)
    #expect(composed.width == 200 && composed.height == 200)
}

@Test func recommendedModelsAndUncensoredDeepSeekDisambiguation() {
    let catalog: [CatalogModel] = [
        CatalogModel(id: "other/random", name: "Random", group: "other"),
        CatalogModel(id: "google/gemma-4-27b", name: "Gemma 4 27B", group: "google"),
        CatalogModel(id: "google/gemini-3-flash-lite", name: "Gemini 3 Flash Lite", group: "google"),
        CatalogModel(id: "x-ai/grok-4.1-fast", name: "Grok 4.1 Fast", group: "x-ai"),
        CatalogModel(id: "anthropic/claude-haiku-5.5", name: "Claude Haiku 5.5", group: "anthropic"),
        CatalogModel(id: "openai/gpt-6-luna", name: "GPT-6 Luna", group: "openai"),
        CatalogModel(id: "arnict/deepseek-v4.1-flash-1214-uncensored", name: "DeepSeek V4.1 Flash 1214 Uncensored (FP8)", group: "arnict"),
        CatalogModel(id: "dealignai/deepseek-v4.1-flash-1214-uncensored", name: "DeepSeek V4.1 Flash 1214 Uncensored", group: "dealignai"),
        CatalogModel(id: "deepseek/deepseek-v4.1-flash-1214-uncensored", name: "DeepSeek V4.1 Flash 1214 Uncensored", group: "deepseek"),
        CatalogModel(id: "deepseek/deepseek-v4.1-flash", name: "DeepSeek V4.1 Flash", group: "deepseek"),
    ]
    let split = CatalogModel.partitioned(catalog)
    #expect(split.others.map(\.id) == ["other/random"])
    #expect(split.recommended.first?.id == "deepseek/deepseek-v4.1-flash")
    let uncensoredLabels = split.recommended.filter(\.isUncensoredDeepSeek).map { $0.displayLabel(in: catalog) }
    #expect(uncensoredLabels == [
        "[arnict] DeepSeek V4.1 Flash 1214 Uncensored (FP8)",
        "[dealignai] DeepSeek V4.1 Flash 1214 Uncensored",
        "[deepseek] DeepSeek V4.1 Flash 1214 Uncensored",
    ])
    #expect(split.recommended.suffix(5).map(\.id) == [
        "openai/gpt-6-luna",
        "anthropic/claude-haiku-5.5",
        "x-ai/grok-4.1-fast",
        "google/gemini-3-flash-lite",
        "google/gemma-4-27b",
    ])
    #expect(OCRMode.device.title.contains("추천"))
}
