import CoreGraphics
import CoreText
import Foundation
import ImageIO

/// 클라우드 Vision에 보낼 이미지. 영역마다 번호를 붙여, 모델이 좌표 대신 번호로 답하게 한다.
public enum Sheet {
    public enum Sizing: Equatable, Sendable {
        case original, percent(Double), maxEdge(Int)

        public init?(_ text: String) {
            if text.hasSuffix("%"), let value = Double(text.dropLast()), value > 0, value <= 100 { self = .percent(value) }
            else if text.hasSuffix("px"), let value = Int(text.dropLast(2)), value > 0 { self = .maxEdge(value) }
            else { return nil }
        }
    }

    public struct Info: Codable, Sendable {
        public var width, height: Int
        /// 원본 대비 배율.
        public var scale: Double
        /// 글자가 너무 작아져 요청보다 덜 줄였는지.
        public var limited: Bool
        /// 이미지에 적힌 번호와 영역 id.
        public var regions: [String: String]
    }

    static let minimumGlyph = 16.0

    public static func scale(_ sizing: Sizing, longEdge: Int, glyphPixels: Int?) -> (scale: Double, limited: Bool) {
        let wanted: Double = switch sizing {
        case .original: 1
        case .percent(let value): value / 100
        case .maxEdge(let edge): min(1, Double(edge) / Double(longEdge))
        }
        guard let glyphPixels, glyphPixels > 0 else { return (wanted, false) }
        let floor = min(1, minimumGlyph / Double(glyphPixels))
        return wanted < floor ? (floor, true) : (wanted, false)
    }

    public static func make(_ image: CGImage, regions: [Region], wholePage: Bool, sizing: Sizing, glyphPixels: Int?) throws -> (jpeg: Data, info: Info) {
        let (scale, limited) = scale(sizing, longEdge: max(image.width, image.height), glyphPixels: glyphPixels)
        let result = wholePage ? try page(image, regions, scale) : try crops(image, regions, scale)
        let info = Info(width: result.width, height: result.height, scale: scale, limited: limited,
                        regions: Dictionary(uniqueKeysWithValues: regions.map { (String($0.order), $0.id) }))
        return (try jpeg(result), info)
    }

    private static let red = CGColor(srgbRed: 0.85, green: 0, blue: 0, alpha: 1), labelHeight = 30.0

    private static func crops(_ image: CGImage, _ regions: [Region], _ scale: Double) throws -> CGImage {
        // 말풍선 밖 글자는 효과음인지 판단할 수 있게 주변을 더 넓게 보여 준다.
        let tiles = try regions.map { region in
            try Raster.crop(image, box: region.textBox, padding: region.detectorClass == .textFree ? 28 : 12, scale: scale, cleaningBubble: false).image
        }
        let sizes = tiles.map { CGSize(width: max(Double($0.width), 56), height: Double($0.height) + labelHeight) }
        let (frames, size) = pack(sizes, maxWidth: 1100, gap: 14)
        let context = try Raster.context(width: Int(size.width), height: Int(size.height))
        for (i, tile) in tiles.enumerated() {
            let y = size.height - frames[i].maxY // CGContext는 왼쪽 아래가 원점
            let picture = CGRect(x: frames[i].minX, y: y, width: Double(tile.width), height: Double(tile.height))
            context.draw(tile, in: picture)
            context.setStrokeColor(red)
            context.stroke(picture, width: 2)
            label(regions[i].order, at: CGPoint(x: frames[i].minX, y: picture.maxY), in: context)
        }
        return try finished(context)
    }

    private static func page(_ image: CGImage, _ regions: [Region], _ scale: Double) throws -> CGImage {
        let w = Int(Double(image.width) * scale), h = Int(Double(image.height) * scale)
        let context = try Raster.context(width: w, height: h)
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        for region in regions {
            var box = region.textBox.pixels(width: w, height: h).insetBy(dx: -5, dy: -5)
            box.origin.y = Double(h) - box.maxY
            context.setStrokeColor(red)
            context.stroke(box, width: 2)
            label(region.order, at: CGPoint(x: max(0, box.minX), y: min(box.maxY, Double(h) - labelHeight)), in: context)
        }
        return try finished(context)
    }

    /// 순서를 유지하며 왼쪽부터 줄지어 놓는다. 좌표는 왼쪽 위가 원점이다.
    static func pack(_ sizes: [CGSize], maxWidth: Double, gap: Double) -> (frames: [CGRect], size: CGSize) {
        var frames: [CGRect] = [], x = gap, y = gap, rowHeight = 0.0, width = 0.0
        for size in sizes {
            if x > gap, x + size.width + gap > maxWidth { (x, y, rowHeight) = (gap, y + rowHeight + gap, 0) }
            frames.append(CGRect(origin: CGPoint(x: x, y: y), size: size))
            x += size.width + gap
            rowHeight = max(rowHeight, size.height)
            width = max(width, x)
        }
        return (frames, CGSize(width: width.rounded(.up), height: (y + rowHeight + gap).rounded(.up)))
    }

    private static func label(_ number: Int, at point: CGPoint, in context: CGContext) {
        let text = CFAttributedStringCreate(nil, "#\(number)" as CFString, [
            kCTFontAttributeName: CTFontCreateUIFontForLanguage(.emphasizedSystem, 22, nil)!,
            kCTForegroundColorAttributeName: CGColor(gray: 1, alpha: 1),
        ] as CFDictionary)!
        let line = CTLineCreateWithAttributedString(text)
        let width = CTLineGetTypographicBounds(line, nil, nil, nil)
        context.setFillColor(red)
        context.fill(CGRect(x: point.x, y: point.y, width: width + 12, height: labelHeight - 2))
        context.textPosition = CGPoint(x: point.x + 6, y: point.y + 6)
        CTLineDraw(line, context)
    }

    private static func finished(_ context: CGContext) throws -> CGImage {
        guard let image = context.makeImage() else { throw MangaError("이미지를 만들 수 없습니다.") }
        return image
    }

    private static func jpeg(_ image: CGImage) throws -> Data {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil) else { throw MangaError("JPEG을 만들 수 없습니다.") }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw MangaError("JPEG을 만들 수 없습니다.") }
        return data as Data
    }
}
