import CoreGraphics
import Foundation
import MangaCore
import UserNotifications

/// 독립된 PageReader(ONNX TextDetector + VisionKit ImageAnalyzer) 인스턴스를 N개 관리하는 병렬 워커 풀.
private actor ReaderPool {
    private var available: [PageReader] = []
    private var created: Int = 0
    private var capacity: Int = 0
    private var waiters: [CheckedContinuation<PageReader, Never>] = []
    private let modelPath: String

    init(modelPath: String, capacity: Int) {
        self.modelPath = modelPath
        self.capacity = max(1, capacity)
    }

    func reconfigure(capacity newCapacity: Int) {
        let clamped = max(1, newCapacity)
        guard clamped != capacity else { return }
        capacity = clamped
        available.removeAll()
        created = 0
    }

    func acquire() async throws -> PageReader {
        if let reader = available.popLast() {
            return reader
        }
        if created < capacity {
            created += 1
            let cpu = ProcessInfo.processInfo.activeProcessorCount
            let threads = max(1, min(4, cpu / max(1, capacity)))
            let detector = try TextDetector(modelPath: modelPath, threads: threads, lowMemory: false)
            return PageReader(detector: detector)
        }
        return await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }

    func release(_ reader: PageReader) {
        if !waiters.isEmpty {
            let next = waiters.removeFirst()
            next.resume(returning: reader)
        } else if available.count < capacity {
            available.append(reader)
        }
    }
}

/// 단일 이미지 / 다중 ZIP 작업을 관리하고 독립 MangaCore 워커 풀로 병렬 실행한다.
/// 일시정지/재개, 이미 번역된 페이지 재사용(체크포인트), 일일 비용 상한, ZIP/CBZ/PDF 내보내기를 지원한다.
@MainActor
public final class TranslationEngine: ObservableObject {
    @Published public var jobs: [TranslationJob] = []
    @Published public var isProcessing: Bool = false

    private let store: LibraryStore
    private let apiClient: APIClient
    private let translator: TranslatorService
    private var activeTask: Task<Void, Never>?
    private var activeJobID: UUID?
    private var pauseRequestedJobID: UUID?
    private var readerPool: ReaderPool?

    public init(store: LibraryStore) {
        self.store = store
        self.apiClient = APIClient()
        self.translator = TranslatorService(client: apiClient)
    }

    public func enqueueFiles(_ urls: [URL]) {
        let lang = store.settings.targetLanguage
        let format = store.settings.exportFormat
        let zips = urls.filter { ZipHelper.isZip($0) }
        let images = urls.filter { ZipHelper.isSupportedImage($0) }.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }

        for zip in zips {
            let job = TranslationJob(
                title: zip.deletingPathExtension().lastPathComponent,
                sourceKind: .zip,
                sourcePaths: [zip.path],
                targetLanguage: lang,
                exportFormat: format
            )
            jobs.insert(job, at: 0)
        }
        if !images.isEmpty {
            let title = images.count == 1
                ? images[0].deletingPathExtension().lastPathComponent
                : "\(images[0].deletingPathExtension().lastPathComponent) 외 \(images.count - 1)장"
            let job = TranslationJob(
                title: title,
                sourceKind: .images,
                sourcePaths: images.map(\.path),
                targetLanguage: lang,
                exportFormat: format
            )
            jobs.insert(job, at: 0)
        }
        startQueueIfNeeded()
    }

    public func pauseJob(id: UUID) {
        guard let idx = jobs.firstIndex(where: { $0.id == id }) else { return }
        if jobs[idx].status == .queued {
            jobs[idx].status = .paused
        } else if jobs[idx].status == .running, activeJobID == id {
            pauseRequestedJobID = id
            activeTask?.cancel()
        }
    }

    public func resumeOrRetryJob(id: UUID) {
        guard let idx = jobs.firstIndex(where: { $0.id == id }) else { return }
        guard [.paused, .failed, .cancelled].contains(jobs[idx].status) else { return }
        jobs[idx].status = .queued
        jobs[idx].errorMessage = nil
        jobs[idx].finishedAt = nil
        startQueueIfNeeded()
    }

    public func cancelJob(id: UUID) {
        guard let idx = jobs.firstIndex(where: { $0.id == id }) else { return }
        if activeJobID == id {
            pauseRequestedJobID = nil
            activeTask?.cancel()
        }
        jobs[idx].status = .cancelled
        jobs[idx].finishedAt = Date()
    }

    public func cancelAll() {
        pauseRequestedJobID = nil
        activeTask?.cancel()
        activeTask = nil
        activeJobID = nil
        isProcessing = false
        for i in jobs.indices where jobs[i].status == .running || jobs[i].status == .queued {
            jobs[i].status = .cancelled
            jobs[i].finishedAt = Date()
        }
    }

    public func clearFinishedJobs() {
        jobs.removeAll { $0.status == .completed || $0.status == .failed || $0.status == .cancelled }
    }

    /// 이미 완료된 라이브러리 작품을 지정한 형식(ZIP/CBZ/PDF/폴더)으로 다시 내보낸다.
    public func exportWork(_ work: WorkItem, format: ExportFormat) throws -> URL {
        let translatedDir = store.worksDirectory
            .appendingPathComponent(work.directoryName, isDirectory: true)
            .appendingPathComponent("translated", isDirectory: true)
        return try ExportHelper.export(
            translatedDirectory: translatedDir,
            title: work.title,
            language: work.targetLanguage,
            format: format,
            to: store.defaultOutputDirectory
        )
    }

    private func startQueueIfNeeded() {
        guard !isProcessing else { return }
        isProcessing = true
        activeTask = Task {
            while let idx = jobs.lastIndex(where: { $0.status == .queued }) {
                if Task.isCancelled { break }
                let jobID = jobs[idx].id
                activeJobID = jobID
                await processJob(id: jobID)
                activeJobID = nil
            }
            isProcessing = false
            activeTask = nil
        }
    }

    private func resolveModelChain() throws -> [(provider: ProviderConfig, apiKey: String, modelID: String)] {
        let s = store.settings
        guard !s.translationProviderID.isEmpty,
              let mainProvider = store.provider(for: s.translationProviderID),
              !s.translationModelID.isEmpty else {
            throw APIError("먼저 설정 창(⌘,)에서 API를 연결해 주세요.", action: .key)
        }
        guard let mainKey = KeychainStore.read(mainProvider.id), !mainKey.isEmpty else {
            throw APIError("\(mainProvider.name)의 API 키가 Keychain에 없습니다. 설정 창에서 다시 연결해 주세요.", action: .key)
        }
        var chain: [(ProviderConfig, String, String)] = [(mainProvider, mainKey, s.translationModelID)]
        if !s.fallbackProviderID.isEmpty,
           s.fallbackModelID != "none",
           let fbProvider = store.provider(for: s.fallbackProviderID),
           let fbKey = KeychainStore.read(fbProvider.id), !fbKey.isEmpty {
            if !(fbProvider.id == mainProvider.id && s.fallbackModelID == s.translationModelID) {
                chain.append((fbProvider, fbKey, s.fallbackModelID))
            }
        }
        return chain
    }

    private func ensureReaderPool(capacity: Int) async throws -> ReaderPool {
        if let readerPool {
            await readerPool.reconfigure(capacity: capacity)
            return readerPool
        }
        let candidates = [
            Bundle.main.path(forResource: "detector-v4-s_int8", ofType: "onnx"),
            URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("../vendor/detector/detector-v4-s_int8.onnx").path,
            URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("vendor/detector/detector-v4-s_int8.onnx").path,
        ].compactMap { $0 }
        guard let modelPath = candidates.first(where: { FileManager.default.fileExists(atPath: $0) }) else {
            throw MangaError("검출 모델 파일(detector-v4-s_int8.onnx)을 찾을 수 없습니다.")
        }
        let pool = ReaderPool(modelPath: modelPath, capacity: capacity)
        readerPool = pool
        return pool
    }

    private struct PageOutcome: Sendable {
        var record: PageRecord
        var inputTokens: Int
        var outputTokens: Int
        var reasoningTokens: Int
        var estimatedUsd: Double?
        var skippedFromCache: Bool
    }

    private func processJob(id jobID: UUID) async {
        guard let startIdx = jobs.firstIndex(where: { $0.id == jobID }) else { return }
        jobs[startIdx].status = .running
        jobs[startIdx].errorMessage = nil
        if jobs[startIdx].startedAt == nil { jobs[startIdx].startedAt = Date() }

        let job = jobs[startIdx]
        let settings = store.settings
        let glossaryText = store.activeGlossaryText
        let workDirName = "\(job.id.uuidString)"
        let workDir = store.worksDirectory.appendingPathComponent(workDirName, isDirectory: true)
        let originalsDir = workDir.appendingPathComponent("originals", isDirectory: true)
        let translatedDir = workDir.appendingPathComponent("translated", isDirectory: true)
        let layersDir = workDir.appendingPathComponent("layers", isDirectory: true)
        let tempExtract = FileManager.default.temporaryDirectory.appendingPathComponent("MangaLensStudio-Zip-\(job.id.uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempExtract) }

        do {
            guard store.isWithinDailyLimit() else {
                throw APIError("오늘의 비용 상한($\(String(format: "%.2f", settings.dailyUsdLimit)))에 도달해 멈췄습니다. 설정 창에서 변경할 수 있습니다.", action: .limit)
            }
            let modelChain = try resolveModelChain()
            let workerCount = settings.effectiveWorkerCores
            let pool = try await ensureReaderPool(capacity: workerCount)
            let catalogPrice = store.catalogs[modelChain[0].provider.id]?.first(where: { $0.id == modelChain[0].modelID })?.price
            let translator = self.translator

            try FileManager.default.createDirectory(at: originalsDir, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: translatedDir, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: layersDir, withIntermediateDirectories: true)

            let imageURLs: [URL]
            if job.sourceKind == .zip, let zipPath = job.sourcePaths.first {
                imageURLs = try await Task.detached(priority: .userInitiated) {
                    try ZipHelper.extractImages(from: URL(fileURLWithPath: zipPath), to: tempExtract)
                }.value
            } else {
                imageURLs = job.sourcePaths.map { URL(fileURLWithPath: $0) }
            }
            guard !imageURLs.isEmpty else {
                throw MangaError("번역할 이미지 파일이 없습니다.")
            }
            if let idx = jobs.firstIndex(where: { $0.id == jobID }) {
                jobs[idx].totalPages = imageURLs.count
            }

            let visionConfig: (ProviderConfig, String, String)? = {
                guard settings.ocrMode != .device,
                      let vp = store.provider(for: settings.visionProviderID),
                      let vk = KeychainStore.read(vp.id), !vk.isEmpty,
                      !settings.visionModelID.isEmpty else { return nil }
                return (vp, vk, settings.visionModelID)
            }()

            let concurrency = min(workerCount, imageURLs.count)
            let isLight = ProcessInfo.processInfo.physicalMemory <= 8 << 30
            var completedRecords: [PageRecord] = []
            var failedIndices: [Int] = []
            var totalIn = job.inputTokens
            var totalOut = job.outputTokens
            var totalReason = job.reasoningTokens
            var totalUsd = job.estimatedUsd

            try await withThrowingTaskGroup(of: PageOutcome.self) { group in
                var nextIdx = 0

                @MainActor
                func submitNext() throws {
                    guard nextIdx < imageURLs.count else { return }
                    guard store.isWithinDailyLimit() else {
                        throw APIError("오늘의 비용 상한에 도달해 중단했습니다.", action: .limit)
                    }
                    let pageIdx = nextIdx
                    let srcURL = imageURLs[pageIdx]
                    nextIdx += 1
                    group.addTask(priority: .userInitiated) {
                        let pageReader = try await pool.acquire()
                        do {
                            let outcome = try await Self.processSinglePage(
                                pageIdx: pageIdx,
                                srcURL: srcURL,
                                originalsDir: originalsDir,
                                translatedDir: translatedDir,
                                layersDir: layersDir,
                                settings: settings,
                                glossaryText: glossaryText,
                                targetLanguage: job.targetLanguage,
                                modelChain: modelChain,
                                visionConfig: visionConfig,
                                catalogPrice: catalogPrice,
                                pageReader: pageReader,
                                translator: translator,
                                light: isLight
                            )
                            await pool.release(pageReader)
                            return outcome
                        } catch {
                            await pool.release(pageReader)
                            throw error
                        }
                    }
                }

                for _ in 0..<concurrency {
                    try submitNext()
                }

                for try await outcome in group {
                    completedRecords.append(outcome.record)
                    if outcome.record.failedLines > 0 {
                        failedIndices.append(outcome.record.index)
                    }
                    if !outcome.skippedFromCache {
                        totalIn += outcome.inputTokens
                        totalOut += outcome.outputTokens
                        totalReason += outcome.reasoningTokens
                        if let usd = outcome.estimatedUsd {
                            totalUsd += usd
                        }
                        store.recordSpend(usd: outcome.estimatedUsd)
                    }
                    if let idx = jobs.firstIndex(where: { $0.id == jobID }) {
                        jobs[idx].completedPages = completedRecords.count
                        jobs[idx].failedPageIndices = failedIndices.sorted()
                        jobs[idx].inputTokens = totalIn
                        jobs[idx].outputTokens = totalOut
                        jobs[idx].reasoningTokens = totalReason
                        jobs[idx].estimatedUsd = totalUsd
                    }
                    try submitNext()
                }
            }

            let pages = completedRecords.sorted { $0.index < $1.index }

            var outputPath: String?
            if job.sourceKind == .zip || job.exportFormat != .zip {
                let outputDir = store.defaultOutputDirectory
                let dest = try await Task.detached(priority: .userInitiated) {
                    try ExportHelper.export(
                        translatedDirectory: translatedDir,
                        title: job.title,
                        language: job.targetLanguage,
                        format: job.exportFormat,
                        to: outputDir
                    )
                }.value
                outputPath = dest.path
            }

            let work = WorkItem(
                title: job.title,
                targetLanguage: job.targetLanguage,
                directoryName: workDirName,
                outputZipPath: outputPath,
                pages: pages,
                inputTokens: totalIn,
                outputTokens: totalOut,
                estimatedUsd: totalUsd
            )
            store.addWork(work)
            if let idx = jobs.firstIndex(where: { $0.id == jobID }) {
                jobs[idx].workID = work.id
                jobs[idx].outputZipPath = outputPath
                jobs[idx].status = .completed
                jobs[idx].finishedAt = Date()
            }
            Self.notifyCompletion(title: job.title, pages: pages.count)
        } catch is CancellationError {
            if let idx = jobs.firstIndex(where: { $0.id == jobID }) {
                if pauseRequestedJobID == jobID {
                    pauseRequestedJobID = nil
                    jobs[idx].status = .paused
                } else {
                    jobs[idx].status = .cancelled
                    jobs[idx].finishedAt = Date()
                }
            }
        } catch {
            if let idx = jobs.firstIndex(where: { $0.id == jobID }) {
                jobs[idx].status = .failed
                jobs[idx].errorMessage = error.localizedDescription
                jobs[idx].finishedAt = Date()
            }
        }
    }

    /// 한 쪽 처리: 이미 번역된 파일이 있으면 재사용(체크포인트) + 검출 캐시 공유 + (지우기 ∥ 번역) 병렬 실행.
    private static func processSinglePage(
        pageIdx: Int,
        srcURL: URL,
        originalsDir: URL,
        translatedDir: URL,
        layersDir: URL,
        settings: StudioSettings,
        glossaryText: String,
        targetLanguage: TargetLanguage,
        modelChain: [(provider: ProviderConfig, apiKey: String, modelID: String)],
        visionConfig: (ProviderConfig, String, String)?,
        catalogPrice: [Double]?,
        pageReader: PageReader,
        translator: TranslatorService,
        light: Bool
    ) async throws -> PageOutcome {
        try Task.checkCancellation()

        let srcExt = srcURL.pathExtension.lowercased()
        let outExt = srcExt == "png" ? "png" : "jpg"
        let origName = String(format: "%04d_%@", pageIdx + 1, srcURL.lastPathComponent)
        let outName = String(format: "%04d_%@.%@", pageIdx + 1, srcURL.deletingPathExtension().lastPathComponent, outExt)
        let origDest = originalsDir.appendingPathComponent(origName)
        let transDest = translatedDir.appendingPathComponent(outName)

        // 일시정지 후 재개 또는 재시도 시 이미 완료된 쪽은 API를 다시 부르지 않고 재사용한다.
        if FileManager.default.fileExists(atPath: transDest.path) && FileManager.default.fileExists(atPath: origDest.path) {
            let record = PageRecord(
                index: pageIdx,
                fileName: outName,
                originalRelativePath: "originals/\(origName)",
                translatedRelativePath: "translated/\(outName)",
                translatedLines: 0,
                failedLines: 0
            )
            return PageOutcome(record: record, inputTokens: 0, outputTokens: 0, reasoningTokens: 0, estimatedUsd: 0, skippedFromCache: true)
        }

        try? FileManager.default.copyItem(at: srcURL, to: origDest)

        let cgImage = try autoreleasepool { try Raster.load(srcURL) }
        var hasher = Hasher()
        hasher.combine(srcURL.path)
        hasher.combine(pageIdx)
        let imageKey = hasher.finalize()

        let ocrLang: SourceLanguage = settings.sourceLanguage == .japanese ? .japanese : .automatic
        // keepWeak: true로 읽어야 erase()의 영역 ID(r01, r02...)와 1:1로 정확히 일치한다.
        let readResult = try await pageReader.read(cgImage, keepWeak: true, language: ocrLang, light: light, key: imageKey)

        async let erasedRegionsTask: [ErasedRegion] = Task.detached(priority: .userInitiated) {
            try autoreleasepool { try pageReader.erase(cgImage, light: light, key: imageKey) }
        }.value

        var totalIn = 0
        var totalOut = 0
        var totalReason = 0
        var knownCost = 0.0
        var hasPrice = catalogPrice != nil

        var effectiveRegions = readResult.regions
        if let vc = visionConfig, settings.ocrMode != .device {
            let chosen = effectiveRegions.filter { settings.ocrMode == .cloud || $0.needsVision }
            if !chosen.isEmpty, let sheet = try? Sheet.make(cgImage, regions: chosen, wholePage: false, sizing: .original, glyphPixels: readResult.glyphPixels) {
                if let vRes = try? await translator.readVisionSheet(
                    provider: vc.0, apiKey: vc.1, modelID: vc.2,
                    jpegBase64: sheet.jpeg.base64EncodedString(),
                    numbers: chosen.map(\.order),
                    sourceLanguage: settings.sourceLanguage
                ) {
                    totalIn += vRes.usage.input
                    totalOut += vRes.usage.output
                    totalReason += vRes.usage.reasoning
                    effectiveRegions = effectiveRegions.compactMap { region in
                        if let answer = vRes.results[region.order] {
                            var updated = region
                            updated.source = answer.text
                            let isSpeech = answer.kind == "speech" || answer.kind == "monologue" || (region.detectorClass == .textBubble && answer.kind == "sfx")
                            return isSpeech ? updated : nil
                        }
                        return region.weak ? nil : region
                    }
                }
            }
        } else {
            // device 모드에서도 말풍선 안에 읽힌 글자가 있으면 약한 후보라도 버리지 않는다.
            effectiveRegions = effectiveRegions.filter { region in
                !region.weak || (region.detectorClass == .textBubble && !region.source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }

        let dialogueLines = effectiveRegions
            .filter { !$0.source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .map { DialogueLine(n: $0.order, kind: $0.detectorClass == .textBubble ? "speech" : "monologue", text: $0.source) }

        var translatedMap: [Int: String] = [:]
        var failedCount = 0
        if !dialogueLines.isEmpty {
            let tr = try await translator.translate(
                lines: dialogueLines,
                models: modelChain,
                sourceLanguage: settings.sourceLanguage,
                targetLanguage: targetLanguage,
                previous: [],
                glossary: glossaryText
            )
            translatedMap = tr.translated
            failedCount = tr.failed.count
            totalIn += tr.usage.input
            totalOut += tr.usage.output
            totalReason += tr.usage.reasoning
            if let price = catalogPrice {
                knownCost += (Double(tr.usage.input) * price[0] + Double(tr.usage.output) * price[1]) / 1_000_000
            } else {
                hasPrice = false
            }
        }

        let erasedRegions = try await erasedRegionsTask
        let erasedByID = Dictionary(uniqueKeysWithValues: erasedRegions.map { ($0.id, $0) })

        let bubbles: [EditableBubble] = effectiveRegions.compactMap { region in
            guard let ko = translatedMap[region.order] else { return nil }
            return EditableBubble(
                id: region.id,
                order: region.order,
                originalText: region.source,
                translatedText: ko,
                textBox: region.textBox,
                erased: erasedByID[region.id]
            )
        }
        let layerData = PageLayerData(pageIndex: pageIdx, width: cgImage.width, height: cgImage.height, items: bubbles)
        let layerDest = layersDir.appendingPathComponent(String(format: "%04d.json", pageIdx + 1))
        if let encodedLayer = try? JSONEncoder().encode(layerData) {
            try? encodedLayer.write(to: layerDest, options: .atomic)
        }

        try autoreleasepool {
            let finalImage = try PageComposer.compose(original: cgImage, items: bubbles)
            try PageComposer.saveImage(finalImage, to: transDest)
        }

        let record = PageRecord(
            index: pageIdx,
            fileName: outName,
            originalRelativePath: "originals/\(origName)",
            translatedRelativePath: "translated/\(outName)",
            translatedLines: translatedMap.count,
            failedLines: failedCount
        )
        return PageOutcome(
            record: record,
            inputTokens: totalIn,
            outputTokens: totalOut,
            reasoningTokens: totalReason,
            estimatedUsd: hasPrice ? knownCost : nil,
            skippedFromCache: false
        )
    }

    private static func notifyCompletion(title: String, pages: Int) {
        guard Bundle.main.bundleIdentifier != nil else { return }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { granted, _ in
            guard granted else { return }
            let content = UNMutableNotificationContent()
            content.title = "번역 완료 — MangaLens Studio"
            content.body = "\(title) (\(pages)쪽) 번역·역식이 완료되었습니다."
            content.sound = .default
            let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
            UNUserNotificationCenter.current().add(request)
        }
    }
}
