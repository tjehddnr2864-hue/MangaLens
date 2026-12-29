import CoreGraphics
import Foundation
import Vision
import VisionKit

/// 만화에 쓰인 언어. 자동 인식은 글자를 읽을 때 언어까지 함께 판단한다.
/// 2026-12-27 실측(일본 만화 14쪽, 대사 181개): 두 OCR이 일치한 정답이 일본어 고정 117개, 자동 115개. 속도는 같다.
public enum SourceLanguage: String, Codable, Sendable, CaseIterable { case japanese = "ja", automatic = "auto" }

public enum AppleOCR {
    public struct Line: Sendable {
        public var text: String
        public var box: Box
        public init(text: String, box: Box) { (self.text, self.box) = (text, box) }
    }

    /// 쪽 전체를 읽는다. 세로로 긴 이미지는 통째로 넣으면 글자를 거의 못 읽으므로 나눠 읽는다.
    public static func documentLines(_ image: CGImage, language: SourceLanguage = .japanese) async throws -> [Line] {
        var request = RecognizeDocumentsRequest()
        request.textRecognitionOptions.automaticallyDetectLanguage = language == .automatic
        request.textRecognitionOptions.recognitionLanguages = (language == .japanese ? ["ja-JP"] : ["ja-JP", "zh-Hans", "zh-Hant", "en-US", "ko-KR"])
            .map(Locale.Language.init(identifier:))
        var lines: [Line] = []
        for tile in Layout.tiles(width: image.width, height: image.height) {
            guard let part = image.cropping(to: CGRect(x: 0, y: tile.lowerBound, width: image.width, height: tile.count)) else {
                throw MangaError("이미지를 자를 수 없습니다.")
            }
            let scale = Double(tile.count) / Double(image.height), offset = Double(tile.lowerBound) / Double(image.height)
            lines += try await request.perform(on: part).flatMap { $0.document.text.lines }.map {
                let b = $0.boundingRegion.boundingBox // 왼쪽 아래가 원점
                return Line(text: $0.transcript, box: Box(b.origin.x, (1 - b.origin.y - b.height) * scale + offset,
                                                          b.origin.x + b.width, (1 - b.origin.y) * scale + offset))
            }
        }
        return mergeOverlaps(lines)
    }

    /// 겹친 구간에서 두 번 읽은 줄은 잘리지 않은 긴 쪽만 남긴다.
    static func mergeOverlaps(_ lines: [Line]) -> [Line] {
        lines.sorted { $0.box.area > $1.box.area }.reduce(into: []) { kept, line in
            if !kept.contains(where: { $0.box.containment(line.box) > 0.6 }) { kept.append(line) }
        }
    }

    /// 줄마다 가장 많이 겹치는 영역 하나에만 넣는다.
    public static func assign(_ lines: [Line], to boxes: [Box]) -> [[Line]] {
        var groups = [[Line]](repeating: [], count: boxes.count)
        for line in lines {
            let best = boxes.indices.max { boxes[$0].overlap(line.box) < boxes[$1].overlap(line.box) }
            if let best, boxes[best].overlap(line.box) > line.box.area * 0.4 { groups[best].append(line) }
        }
        return groups
    }

    static func isVertical(_ group: [Line]) -> Bool { group.filter { $0.box.height > $0.box.width }.count * 2 >= group.count }

    /// 띄어 쓰는 글(영어 등)만 줄 사이에 빈칸을 넣는다.
    static func joinLines(_ lines: [String]) -> String {
        lines.reduce(into: "") { result, line in
            let spaced = result.last.map { $0.isASCII && !$0.isWhitespace } ?? false && line.first?.isASCII ?? false
            result += (spaced ? " " : "") + line
        }
    }

    /// 세로쓰기는 오른쪽 줄부터, 가로쓰기는 위 줄부터 잇는다.
    public static func join(_ group: [Line]) -> String {
        guard isVertical(group) else { return joinLines(group.sorted { $0.box.y0 < $1.box.y0 }.map(\.text)) }
        let main = group.map(\.box.width).max() ?? 0
        return group.filter { $0.box.width > main * 0.6 || $0.text.count == 1 }
            .sorted { $0.box.midX > $1.box.midX }.map(\.text).joined()
    }

    /// 영역 하나를 확대해 읽는다. 글자만 돌려주고 위치는 알려 주지 않는다.
    public static func analyze(_ crop: CGImage, with analyzer: ImageAnalyzer, language: SourceLanguage = .japanese) async throws -> String {
        guard ImageAnalyzer.isSupported, !Memory.isTight else { return "" } // 문서 OCR만으로 계속한다. 확정되지 않으므로 클라우드가 확인한다.
        var configuration = ImageAnalyzer.Configuration([.text])
        // 비워 두면 언어를 스스로 판단한다.
        configuration.locales = language == .japanese ? ["ja-JP"] : []
        return try await analyzer.analyze(crop, orientation: .up, configuration: configuration).transcript
    }
}
