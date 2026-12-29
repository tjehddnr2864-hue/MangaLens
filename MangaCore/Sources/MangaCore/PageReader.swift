import CoreGraphics
import Dispatch
import Foundation
import VisionKit

/// 한 쪽을 검출하고, OCR 두 개로 읽어 교차 확인한다.
public final class PageReader {
    private let detector: TextDetector
    private let analyzer = ImageAnalyzer()

    public init(detector: TextDetector) { self.detector = detector }

    /// 글자를 읽기 전에 정해지는 것들. 같은 이미지면 항상 같은 순서로 나온다.
    private struct Layouted {
        var texts: [Detection], bubbles: [Box]
        func bubble(_ i: Int) -> Box? { Layout.bubble(for: texts[i].box, in: bubbles) }
    }

    private func layout(_ image: CGImage, _ key: Int?) throws -> Layouted {
        let detections = try detector.detect(image, key: key)
        let unordered = detections.filter { $0.kind != .bubble }
        let weak = Set(unordered.indices.filter { detector.isWeak(unordered[$0]) })
        return Layouted(texts: Layout.readingOrder(unordered.map(\.box), weak: weak).map { unordered[$0] },
                        bubbles: detections.filter { $0.kind == .bubble && !detector.isWeak($0) }.map(\.box))
    }

    private static func id(_ number: Int) -> String { number < 10 ? "r0\(number)" : "r\(number)" }

    /// 모든 글자를 지운 조각을 만든다. id는 keepWeak로 읽은 read의 결과와 같다. 읽기와 동시에 부를 수 있다.
    public func erase(_ image: CGImage, light: Bool = false, key: Int? = nil) throws -> [ErasedRegion] {
        let page = try layout(image, key), eraser = try Eraser(image, light: light)
        let blocked = page.texts.filter { !detector.isWeak($0) }.map(\.box)
        var results = [Result<ErasedRegion, Error>?](repeating: nil, count: page.texts.count)
        results.withUnsafeMutableBufferPointer { buffer in
            nonisolated(unsafe) let buffer = buffer
            DispatchQueue.concurrentPerform(iterations: buffer.count) { i in
                let text = page.texts[i]
                buffer[i] = Result {
                    let region = Region(id: Self.id(i + 1), order: i + 1, kind: .undetermined, detectorClass: text.kind, score: text.score,
                                        textBox: text.box, bubbleBox: page.bubble(i), reading: .unread, source: "", documentsText: "",
                                        analyzerText: "", weak: false, needsVision: false)
                    return try ErasedRegion(region.id, eraser.erase(region, others: blocked.filter { $0 != text.box }))
                }
            }
        }
        return try results.map { try $0!.get() }
    }

    /// light: 두 OCR을 차례로 돌려 메모리를 덜 쓴다. 결과는 같다.
    /// keepWeak: 약한 후보도 남긴다. 클라우드 Vision으로 종류를 판정할 때만 켠다.
    public func read(_ image: CGImage, keepWeak: Bool = false, language: SourceLanguage = .japanese, light: Bool = false, key: Int? = nil) async throws -> PageResult {
        let clock = ContinuousClock(), start = clock.now
        let page = try layout(image, key), texts = page.texts
        let detected = clock.now

        // 두 OCR을 동시에 돌린다. 자동 인식은 가로쓰기인지 먼저 알아야 하므로 차례로 한다.
        async let lines = AppleOCR.documentLines(image, language: language)
        if light { _ = try await lines }
        let horizontal = language == .automatic
            ? AppleOCR.assign(try await lines, to: texts.map(\.box)).map { !$0.isEmpty && !AppleOCR.isVertical($0) }
            : [Bool](repeating: false, count: texts.count)
        var reads: [(text: String, columns: [ClosedRange<Double>])] = [] // ImageAnalyzer는 한꺼번에 맡겨도 차례로 처리한다.
        for (i, text) in texts.enumerated() {
            // 가로쓰기에서는 글자 하나하나가 세로줄처럼 보여 후리가나로 잘못 지울 수 있다.
            let crop = try Raster.crop(image, box: text.box, padding: 8, scale: 2, cleaningBubble: text.kind == .textBubble && !horizontal[i])
            reads.append((try await AppleOCR.analyze(crop.image, with: analyzer, language: language), crop.columns))
        }
        let documents = AppleOCR.assign(try await lines, to: texts.map(\.box))

        var regions: [Region] = []
        for (i, text) in texts.enumerated() {
            let lines = documents[i], (analyzed, columns) = reads[i]
            let weak = detector.isWeak(text) && !CrossCheck.looksLikeDialogue(analyzed.isEmpty ? AppleOCR.join(lines) : analyzed, language: language)
            if weak && !keepWeak { continue }
            let documentsText = AppleOCR.join(lines)
            let missed = CrossCheck.hasMissedColumn(columns, lines: lines.map(\.box))
            let (source, reading) = CrossCheck.resolve(documents: documentsText, analyzer: analyzed, missedColumn: missed)
            let number = regions.count + 1
            regions.append(Region(id: Self.id(number), order: number,
                                  kind: text.kind == .textBubble ? .speech : .undetermined, detectorClass: text.kind,
                                  score: (text.score * 1000).rounded() / 1000, textBox: text.box,
                                  bubbleBox: page.bubble(i), reading: reading, source: source,
                                  documentsText: documentsText, analyzerText: analyzed, weak: weak,
                                  needsVision: reading != .confirmed || text.kind == .textFree))
        }
        let end = clock.now
        let glyphs = documents.joined().map { min($0.box.width * Double(image.width), $0.box.height * Double(image.height)) }.sorted()
        return PageResult(width: image.width, height: image.height, regions: regions,
                          glyphPixels: glyphs.isEmpty ? nil : Int(glyphs[glyphs.count / 2]), milliseconds: .init(
            detect: (detected - start).ms, ocr: (end - detected).ms, total: (end - start).ms))
    }
}

/// 화면에 얹을 조각. patch는 base64로 쓴 PNG이다.
public struct ErasedRegion: Codable, Sendable {
    public var id: String, method: Erasure.Method, patch: String?, patchBox: Box, spans: [[Double]], background: Int, glyph: Int

    init(_ id: String, _ erasure: Erasure) throws {
        self.id = id
        method = erasure.method
        patch = try erasure.patch.map { try Raster.png($0).base64EncodedString() }
        patchBox = erasure.patchBox
        spans = erasure.spans.map { $0.map { ($0 * 100_000).rounded() / 100_000 } }
        background = erasure.background
        glyph = erasure.glyph
    }
}

private extension Duration {
    var ms: Int { Int(components.seconds) * 1000 + Int(components.attoseconds / 1_000_000_000_000_000) }
}
