#if canImport(CDetector) // Xcode에서는 브리징 헤더로 부른다.
import CDetector
#endif
import CoreGraphics
import Foundation

public struct MangaError: LocalizedError {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

/// 말풍선과 글자의 위치를 찾는다.
public final class TextDetector {
    /// 열어 둔 모델. 메모리를 아낄 때는 두지 않고 쓸 때마다 열고 닫는다. (한 번에 약 0.1초)
    private let kept: OpaquePointer?
    private let modelPath: String, threads: Int
    /// 최근 이미지의 결과. 같은 쪽을 읽고 지울 때 두 번 찾지 않는다.
    private var recent: [(key: Int, found: [Detection])] = []
    private let lock = NSLock()
    /// 말풍선 밖 글자의 기준. 말풍선 쪽은 오검출이 적어 bubbleScore까지 받는다.
    public var minimumScore: Double
    /// 이 점수부터 minimumScore까지는 약한 후보로, 대사처럼 읽힐 때만 쓴다.
    public static let weakScore = 0.2, bubbleScore = 0.3

    public init(modelPath: String, minimumScore: Double = 0.4, threads: Int = 4, lowMemory: Bool = false) throws {
        self.modelPath = modelPath
        self.threads = threads
        self.minimumScore = minimumScore
        kept = lowMemory ? nil : try Self.open(modelPath, threads, lowMemory: false)
    }

    private static func open(_ path: String, _ threads: Int, lowMemory: Bool) throws -> OpaquePointer {
        var error = [CChar](repeating: 0, count: 512)
        guard let handle = mc_detector_create(path, Int32(threads), lowMemory ? 1 : 0, &error, error.count) else {
            throw MangaError("검출 모델을 열 수 없습니다: \(String(cString: error))")
        }
        return handle
    }

    deinit { mc_detector_free(kept) }

    /// key: 이미지를 구분하는 값. 주면 결과를 기억해 다시 쓴다.
    public func detect(_ image: CGImage, key: Int? = nil) throws -> [Detection] {
        if let key, let known = lock.withLock({ recent.first { $0.key == key } }) { return known.found }
        let handle = try kept ?? Self.open(modelPath, threads, lowMemory: true)
        defer { if kept == nil { mc_detector_free(handle) } }
        let found = try detect(image, handle)
        if let key { lock.withLock { recent = recent.suffix(7) + [(key, found)] } }
        return found
    }

    private func detect(_ image: CGImage, _ handle: OpaquePointer) throws -> [Detection] {
        var found: [Detection] = []
        let h = Double(image.height)
        for tile in Layout.tiles(width: image.width, height: image.height) {
            guard let part = image.cropping(to: CGRect(x: 0, y: tile.lowerBound, width: image.width, height: tile.count)) else {
                throw MangaError("이미지를 자를 수 없습니다.")
            }
            found += try run(part, handle).map {
                var d = $0
                let scale = Double(tile.count) / h, offset = Double(tile.lowerBound) / h
                d.box.y0 = d.box.y0 * scale + offset
                d.box.y1 = d.box.y1 * scale + offset
                return d
            }
        }
        return Layout.deduplicate(found)
    }

    /// 글자를 읽어 봐야 쓸지 정할 수 있는 후보인지.
    public func isWeak(_ detection: Detection) -> Bool {
        detection.score < (detection.kind == .textFree ? minimumScore : min(minimumScore, Self.bubbleScore))
    }

    private func run(_ image: CGImage, _ handle: OpaquePointer) throws -> [Detection] {
        var pixels = try Self.tensor(image)
        let capacity = Int(MC_MAX_DETECTIONS)
        var labels = [Int64](repeating: 0, count: capacity)
        var boxes = [Float](repeating: 0, count: capacity * 4)
        var scores = [Float](repeating: 0, count: capacity)
        var error = [CChar](repeating: 0, count: 512)
        let count = mc_detector_run(handle, &pixels, Int64(image.width), Int64(image.height), &labels, &boxes, &scores, &error, error.count)
        guard count >= 0 else { throw MangaError("검출에 실패했습니다: \(String(cString: error))") }

        let classes: [DetectorClass] = [.bubble, .textBubble, .textFree]
        let w = Double(image.width), h = Double(image.height)
        return (0..<Int(count)).compactMap { i in
            guard Double(scores[i]) >= min(minimumScore, Self.weakScore), classes.indices.contains(Int(labels[i])) else { return nil }
            func unit(_ k: Int, _ size: Double) -> Double { min(1, max(0, Double(boxes[i * 4 + k]) / size)) }
            let box = Box(unit(0, w), unit(1, h), unit(2, w), unit(3, h))
            return box.area > 0 ? Detection(kind: classes[Int(labels[i])], box: box, score: Double(scores[i])) : nil
        }
    }

    /// 640×640으로 늘리거나 줄여 0~1 RGB로 바꾼다. (학습할 때와 같은 방식)
    private static func tensor(_ image: CGImage) throws -> [Float] {
        let side = Int(MC_INPUT_SIDE), plane = side * side
        let context = try Raster.context(width: side, height: side)
        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
        guard let data = context.data else { throw MangaError("이미지를 변환할 수 없습니다.") }
        let bytes = data.assumingMemoryBound(to: UInt8.self), stride = context.bytesPerRow
        var tensor = [Float](repeating: 0, count: 3 * plane)
        for y in 0..<side {
            for x in 0..<side {
                let p = y * stride + x * 4
                for c in 0..<3 { tensor[c * plane + y * side + x] = Float(bytes[p + c]) / 255 }
            }
        }
        return tensor
    }
}
