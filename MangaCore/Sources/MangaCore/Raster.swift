import CoreGraphics
import Foundation
import ImageIO

public enum Raster {
    public static func load(_ url: URL) throws -> CGImage {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { throw MangaError("이미지를 열 수 없습니다: \(url.lastPathComponent)") }
        return image
    }

    /// maxPixels를 넘는 이미지는 처음부터 줄여서 연다. 좌표는 비율이므로 결과를 그대로 원본에 쓸 수 있다.
    public static func load(_ data: Data, maxPixels: Int? = nil) throws -> CGImage {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else { throw MangaError("이미지를 열 수 없습니다.") }
        if let maxPixels, let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
           let w = info[kCGImagePropertyPixelWidth] as? Int, let h = info[kCGImagePropertyPixelHeight] as? Int, w * h > maxPixels {
            let edge = Double(max(w, h)) * (Double(maxPixels) / Double(w * h)).squareRoot()
            let options = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: Int(edge)] as [CFString: Any]
            if let small = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) { return small }
        }
        guard let image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCache: false] as CFDictionary) else { throw MangaError("이미지를 열 수 없습니다.") }
        return image
    }

    static func png(_ image: CGImage) throws -> Data {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil) else { throw MangaError("PNG를 만들 수 없습니다.") }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw MangaError("PNG를 만들 수 없습니다.") }
        return data as Data
    }

    /// 흰 바탕의 RGB 캔버스.
    public static func context(width: Int, height: Int) throws -> CGContext {
        guard width > 0, height > 0,
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw MangaError("캔버스를 만들 수 없습니다.") }
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return context
    }

    public struct Crop {
        public var image: CGImage
        /// 글자가 있는 세로줄의 좌우 위치(원본 기준 0~1). cleaningBubble일 때만 구한다.
        public var columns: [ClosedRange<Double>]
    }

    /// 상자를 여백과 함께 잘라 확대한다. cleaningBubble이 true면 말풍선 외곽선과 후리가나를 지운다.
    public static func crop(_ image: CGImage, box: Box, padding: Double, scale: Double, cleaningBubble: Bool) throws -> Crop {
        let rect = box.pixels(width: image.width, height: image.height).insetBy(dx: -padding, dy: -padding).integral
            .intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard let part = image.cropping(to: rect) else { throw MangaError("영역을 자를 수 없습니다.") }
        let w = Int(Double(part.width) * scale), h = Int(Double(part.height) * scale)
        let context = try context(width: w, height: h)
        context.interpolationQuality = .high
        context.draw(part, in: CGRect(x: 0, y: 0, width: w, height: h))
        var columns: [ClosedRange<Double>] = []
        if cleaningBubble, let data = context.data {
            let bytes = data.assumingMemoryBound(to: UInt8.self), stride = context.bytesPerRow
            func erase(_ x: Int, _ y: Int) { for c in 0..<3 { bytes[y * stride + x * 4 + c] = 255 } }
            var ink = (0..<h).map { y in (0..<w).map { x in bytes[y * stride + x * 4 + 1] < 128 } }
            // 외곽선이 본문 줄에 붙으면 줄 폭을 잘못 재므로 먼저 지운다.
            for (x, y) in Outline.pixels(ink: ink) {
                ink[y][x] = false
                for ny in max(0, y - 1)...min(h - 1, y + 1) { for nx in max(0, x - 1)...min(w - 1, x + 1) { erase(nx, ny) } }
            }
            let furigana = Furigana.columns(ink: ink)
            columns = Furigana.inkColumns(ink).filter { !furigana.contains($0) }.map {
                func unit(_ x: Int) -> Double { (rect.minX + Double(x) / scale) / Double(image.width) }
                return unit($0.lowerBound)...unit($0.upperBound)
            }
            for column in furigana {
                for y in 0..<h { for x in max(0, column.lowerBound - 1)..<min(w, column.upperBound + 1) { erase(x, y) } }
            }
        }
        guard let result = context.makeImage() else { throw MangaError("이미지를 만들 수 없습니다.") }
        return Crop(image: result, columns: columns)
    }
}

public enum Outline {
    /// 그림 가장자리에 닿아 이어진 선. 글자 둘레에는 여백이 있으므로 말풍선 외곽선이나 배경이다.
    public static func pixels(ink: [[Bool]]) -> [(x: Int, y: Int)] {
        let h = ink.count, w = ink.first?.count ?? 0
        var seen = ink.map { $0.map { !$0 } }, stack: [(x: Int, y: Int)] = [], found: [(x: Int, y: Int)] = []
        func visit(_ x: Int, _ y: Int) {
            guard x >= 0, y >= 0, x < w, y < h, !seen[y][x] else { return }
            seen[y][x] = true
            stack.append((x, y))
        }
        for x in 0..<w { visit(x, 0); visit(x, h - 1) }
        for y in 0..<h { visit(0, y); visit(w - 1, y) }
        while let p = stack.popLast() {
            found.append(p)
            for dy in -1...1 { for dx in -1...1 { visit(p.x + dx, p.y + dy) } }
        }
        return found
    }
}

public enum Furigana {
    /// 세로쓰기에서 본문 줄 바로 오른쪽에 붙은 좁은 줄을 찾는다.
    /// "……"처럼 아주 좁은 줄과, 본문에서 떨어진 줄은 본문으로 본다.
    public static func columns(ink: [[Bool]]) -> [Range<Int>] {
        let columns = inkColumns(ink)
        guard let main = columns.map(\.count).max(), columns.count > 1 else { return [] }

        return zip(columns, columns.dropFirst()).compactMap { left, right in
            let ratio = Double(right.count) / Double(main)
            let gap = Double(right.lowerBound - left.upperBound) / Double(main)
            guard Double(left.count) > Double(main) * 0.7, ratio >= 0.25, ratio <= 0.6, gap < 0.3 else { return nil }
            let glyphs = runs(ink.map { row in right.contains { row[$0] } })
            guard glyphs.count >= 2, Double(glyphs.map(\.count).max() ?? 0) < Double(main) * 0.8 else { return nil }
            return right
        }
    }

    static func inkColumns(_ ink: [[Bool]]) -> [Range<Int>] {
        var hasInk = [Bool](repeating: false, count: ink.first?.count ?? 0)
        for row in ink { for x in row.indices where row[x] { hasInk[x] = true } }
        return runs(hasInk)
    }

    static func runs(_ flags: [Bool]) -> [Range<Int>] {
        var result: [Range<Int>] = [], start: Int?
        for (i, on) in flags.enumerated() {
            if on, start == nil { start = i }
            if !on, let s = start { result.append(s..<i); start = nil }
        }
        if let s = start { result.append(s..<flags.count) }
        return result
    }
}
