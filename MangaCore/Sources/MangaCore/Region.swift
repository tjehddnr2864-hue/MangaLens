import CoreGraphics

/// 원본 이미지 기준 0~1 비율 좌표. 왼쪽 위가 원점이다. JSON에는 [x0, y0, x1, y1]로 쓴다.
public struct Box: Codable, Equatable, Sendable {
    public var x0, y0, x1, y1: Double

    public init(_ x0: Double, _ y0: Double, _ x1: Double, _ y1: Double) {
        (self.x0, self.y0, self.x1, self.y1) = (x0, y0, x1, y1)
    }

    public init(from decoder: Decoder) throws {
        var values = try decoder.unkeyedContainer()
        self.init(try values.decode(Double.self), try values.decode(Double.self),
                  try values.decode(Double.self), try values.decode(Double.self))
    }

    public func encode(to encoder: Encoder) throws {
        var values = encoder.unkeyedContainer()
        for value in [x0, y0, x1, y1] { try values.encode((value * 100_000).rounded() / 100_000) }
    }

    public var width: Double { max(0, x1 - x0) }
    public var height: Double { max(0, y1 - y0) }
    public var area: Double { width * height }
    public var midX: Double { (x0 + x1) / 2 }
    public var midY: Double { (y0 + y1) / 2 }

    public func contains(x: Double, y: Double) -> Bool { x >= x0 && x <= x1 && y >= y0 && y <= y1 }

    public func overlap(_ other: Box) -> Double {
        max(0, min(x1, other.x1) - max(x0, other.x0)) * max(0, min(y1, other.y1) - max(y0, other.y0))
    }

    public func iou(_ other: Box) -> Double {
        let shared = overlap(other)
        return shared == 0 ? 0 : shared / (area + other.area - shared)
    }

    /// 작은 쪽 상자가 겹친 비율. 한 상자가 다른 상자 안에 들어 있으면 1이다.
    public func containment(_ other: Box) -> Double {
        let smaller = min(area, other.area)
        return smaller == 0 ? 0 : overlap(other) / smaller
    }

    public func union(_ o: Box) -> Box { Box(min(x0, o.x0), min(y0, o.y0), max(x1, o.x1), max(y1, o.y1)) }

    public func pixels(width w: Int, height h: Int) -> CGRect {
        CGRect(x: x0 * Double(w), y: y0 * Double(h), width: width * Double(w), height: height * Double(h))
    }
}

public enum DetectorClass: String, Codable, Sendable {
    case bubble, textBubble = "text_bubble", textFree = "text_free"
}

public struct Detection: Equatable, Sendable {
    public var kind: DetectorClass
    public var box: Box
    public var score: Double
    public init(kind: DetectorClass, box: Box, score: Double) { (self.kind, self.box, self.score) = (kind, box, score) }
}

/// 말풍선 밖 글자가 독백인지 효과음인지는 2단계에서 판정한다.
public enum RegionKind: String, Codable, Sendable { case speech, undetermined }

public enum Reading: String, Codable, Sendable {
    /// 두 OCR의 답이 같다.
    case confirmed
    /// 두 답이 다르다. 임시 글자를 쓰되 클라우드 Vision으로 다시 확인할 대상이다.
    case disputed
    /// 아무것도 읽지 못했다. 영역은 목록에 남긴다.
    case unread
}

public struct Region: Codable, Sendable {
    public var id: String
    public var order: Int
    public var kind: RegionKind
    public var detectorClass: DetectorClass
    public var score: Double
    public var textBox: Box
    public var bubbleBox: Box?
    public var reading: Reading
    public var source: String
    public var documentsText: String
    public var analyzerText: String
    /// 점수가 낮고 대사처럼 읽히지도 않은 후보. 클라우드 Vision이 대사라고 답할 때만 쓴다.
    public var weak: Bool
    /// 클라우드 Vision에 물어볼 대상인지.
    public var needsVision: Bool
}

public struct PageResult: Codable, Sendable {
    public struct Timing: Codable, Sendable { public var detect, ocr, total: Int }
    public var width, height: Int
    public var regions: [Region]
    /// 본문 글자 한 자의 크기(px). 압축으로 글자가 너무 작아지는 것을 막는 데 쓴다.
    public var glyphPixels: Int?
    public var milliseconds: Timing
}
