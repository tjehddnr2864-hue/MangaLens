import AppKit
import CoreGraphics
import CoreText
import Foundation
import ImageIO
import MangaCore

public struct TypesetEntry: Sendable {
    public var region: Region
    public var erased: ErasedRegion?
    public var text: String
}

/// 원본 이미지 위에 MangaCore의 지운 패치(ErasedRegion)를 덮고, 번역문을 CoreText로 식자해 최종 이미지를 만든다.
public enum PageComposer {
    public static func compose(original: CGImage, entries: [TypesetEntry]) throws -> CGImage {
        let items = entries.map { entry in
            EditableBubble(
                id: entry.region.id,
                order: entry.region.order,
                originalText: entry.region.source,
                translatedText: entry.text,
                textBox: entry.region.textBox,
                erased: entry.erased
            )
        }
        return try compose(original: original, items: items)
    }

    /// 비파괴 편집 데이터([EditableBubble])를 바탕으로 원본 이미지 위에 지움 패치와 식자를 합성한다.
    public static func compose(original: CGImage, items: [EditableBubble]) throws -> CGImage {
        let width = original.width
        let height = original.height
        let context = try Raster.context(width: width, height: height)
        context.draw(original, in: CGRect(x: 0, y: 0, width: width, height: height))

        let visible = items.filter { !$0.isHidden }

        // 1. 원문 지우기 패치 덮기 (반투명 말풍선 등에서 패치가 원문 영역을 충분히 못 덮으면 부드러운 배경 보정 패치 추가)
        for item in visible {
            let textRect = pixelRect(for: item.textBox, width: Double(width), height: Double(height))
            var covered = false

            if let erased = item.erased,
               let patchBase64 = erased.patch,
               let patchData = Data(base64Encoded: patchBase64),
               let patchImage = try? Raster.load(patchData) {
                let box = erased.patchBox
                let rect = pixelRect(for: box, width: Double(width), height: Double(height))
                context.draw(patchImage, in: rect)
                // 패치가 원문 상자의 70% 이상을 덮었으면 충분한 것으로 본다.
                if item.textBox.area > 0, (box.overlap(item.textBox) / item.textBox.area) >= 0.70 {
                    covered = true
                }
            }

            // 반투명 말풍선·스크린톤 선 등으로 원문 일부가 남은 경우, 원문 상자 영역을 주변 밝기로 깨끗하게 덮어 원문 잔상을 없앤다.
            if !covered && !item.translatedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let bgLuma = CGFloat(item.erased?.background ?? 245) / 255.0
                let padX = max(4.0, textRect.width * 0.08)
                let padY = max(4.0, textRect.height * 0.06)
                let fillRect = textRect.insetBy(dx: -padX, dy: -padY)
                let corner = min(fillRect.width, fillRect.height) * 0.25
                let path = CGPath(roundedRect: fillRect, cornerWidth: corner, cornerHeight: corner, transform: nil)
                context.saveGState()
                context.addPath(path)
                context.setFillColor(CGColor(srgbRed: bgLuma, green: bgLuma, blue: bgLuma, alpha: 0.94))
                context.fillPath()
                context.restoreGState()
            }
        }

        // 2. 번역문 식자
        for item in visible {
            let text = item.translatedText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            var box = targetRect(for: item, width: Double(width), height: Double(height))
            box.origin.x += item.offsetX * Double(width)
            box.origin.y -= item.offsetY * Double(height)
            guard box.width >= 12, box.height >= 12 else { continue }

            let bg = item.erased?.background ?? 255
            let isDarkBg: Bool = if let forceDark = item.forceDarkText { !forceDark } else { bg < 128 }
            let needsOutline = item.erased == nil || (item.erased?.method != .bubble && item.erased?.method != .flat)

            // 원본 글자 크기와 말풍선 크기를 함께 고려해 지나치게 작아지지 않도록 적정 최대 글자 크기를 정한다.
            let minDim = min(box.width, box.height)
            let fallbackGlyph = max(18.0, minDim * 0.30)
            let rawGlyph = Double(item.erased?.glyph ?? 0)
            let effectiveGlyph = max(rawGlyph, fallbackGlyph) * max(0.5, min(2.2, item.fontScale))

            drawFittedText(
                text,
                in: box,
                baseFontSize: effectiveGlyph,
                fontName: item.fontName,
                isDarkBackground: isDarkBg,
                outline: needsOutline,
                in: context
            )
        }

        guard let image = context.makeImage() else {
            throw MangaError("최종 역식 이미지를 생성하지 못했습니다.")
        }
        return image
    }

    private static func pixelRect(for box: Box, width: Double, height: Double) -> CGRect {
        CGRect(
            x: box.x0 * width,
            y: height - box.y1 * height,
            width: box.width * width,
            height: box.height * height
        )
    }

    private static func targetRect(for item: EditableBubble, width: Double, height: Double) -> CGRect {
        let textPixel = pixelRect(for: item.textBox, width: width, height: height)

        if let spans = item.erased?.spans, !spans.isEmpty {
            let ys = spans.map { $0[0] }
            if let minY = ys.min(), let maxY = ys.max(), maxY > minY {
                // 타원 말풍선의 위/아래 좁은 끝부분을 제외하고 가운데 구간(30%~70%)의 폭을 기준으로 잡는다.
                let midSpans = spans.filter { $0[0] >= minY + (maxY - minY) * 0.30 && $0[0] <= maxY - (maxY - minY) * 0.30 }
                let active = midSpans.isEmpty ? spans : midSpans
                let widths = active.map { ($0[2] - $0[1], $0[1], $0[2]) }.sorted { $0.0 < $1.0 }
                let median = widths[widths.count / 2]
                let spanRect = CGRect(
                    x: median.1 * width,
                    y: height - maxY * height,
                    width: median.0 * width,
                    height: (maxY - minY) * height
                ).insetBy(dx: 2, dy: 2)

                // spanRect가 원문 상자보다 지나치게 좁아졌다면 원문 상자 폭을 보장한다.
                if spanRect.width >= textPixel.width * 0.85 && spanRect.height >= textPixel.height * 0.7 {
                    return spanRect
                }
            }
        }
        // 원문 상자를 좌우로 소폭(10%) 넓혀 가로 한국어 대사가 자연스럽게 들어가게 한다.
        let padX = min(14.0, textPixel.width * 0.10)
        let padY = min(10.0, textPixel.height * 0.05)
        return textPixel.insetBy(dx: -padX, dy: -padY)
    }

    private static func drawFittedText(
        _ text: String,
        in rect: CGRect,
        baseFontSize: Double,
        fontName: String,
        isDarkBackground: Bool,
        outline: Bool,
        in context: CGContext
    ) {
        let maxSize = max(16.0, min(baseFontSize * 1.15, 72.0))
        let minSize = max(11.0, min(maxSize, 13.0))
        var chosenSize = minSize
        var chosenFrameSize = CGSize.zero

        var size = maxSize
        let step = max(1.0, (maxSize - minSize) / 16.0)
        while size >= minSize {
            let attr = attributed(text, size: size, fontName: fontName, isDarkBackground: isDarkBackground, strokeWidth: 0)
            let framesetter = CTFramesetterCreateWithAttributedString(attr)
            let fit = CTFramesetterSuggestFrameSizeWithConstraints(
                framesetter,
                CFRange(),
                nil,
                CGSize(width: rect.width, height: .greatestFiniteMagnitude),
                nil
            )
            if fit.height <= rect.height && fit.width <= rect.width + 1 {
                chosenSize = size
                chosenFrameSize = fit
                break
            }
            size -= step
        }
        if chosenFrameSize == .zero {
            let attr = attributed(text, size: chosenSize, fontName: fontName, isDarkBackground: isDarkBackground, strokeWidth: 0)
            let framesetter = CTFramesetterCreateWithAttributedString(attr)
            chosenFrameSize = CTFramesetterSuggestFrameSizeWithConstraints(
                framesetter,
                CFRange(),
                nil,
                CGSize(width: rect.width, height: rect.height * 2),
                nil
            )
        }

        let verticalOffset = max(0, (rect.height - chosenFrameSize.height) / 2)
        let drawRect = CGRect(
            x: rect.minX,
            y: rect.minY + verticalOffset,
            width: rect.width,
            height: min(rect.height, chosenFrameSize.height + 6)
        )
        let path = CGPath(rect: drawRect, transform: nil)

        context.saveGState()
        context.textMatrix = .identity
        // 반투명 말풍선이나 배경 위에서도 가독성을 확보하기 위해 얇은 반대색 테두리를 항상 부드럽게 두른다.
        let strokeAttr = attributed(text, size: chosenSize, fontName: fontName, isDarkBackground: isDarkBackground, strokeWidth: outline ? 5.0 : 2.5)
        let strokeSetter = CTFramesetterCreateWithAttributedString(strokeAttr)
        let strokeFrame = CTFramesetterCreateFrame(strokeSetter, CFRange(), path, nil)
        CTFrameDraw(strokeFrame, context)

        let fillAttr = attributed(text, size: chosenSize, fontName: fontName, isDarkBackground: isDarkBackground, strokeWidth: 0)
        let fillSetter = CTFramesetterCreateWithAttributedString(fillAttr)
        let fillFrame = CTFramesetterCreateFrame(fillSetter, CFRange(), path, nil)
        CTFrameDraw(fillFrame, context)
        context.restoreGState()
    }

    private static func attributed(_ text: String, size: Double, fontName: String, isDarkBackground: Bool, strokeWidth: Double) -> CFAttributedString {
        let font = NSFont(name: fontName, size: size) ?? NSFont(name: "AppleSDGothicNeo-SemiBold", size: size) ?? NSFont.systemFont(ofSize: size, weight: .semibold)
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        style.lineBreakMode = .byWordWrapping
        style.lineHeightMultiple = 1.15

        let fg = isDarkBackground ? NSColor.white : NSColor.black
        let bg = isDarkBackground ? NSColor.black : NSColor.white

        var attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .paragraphStyle: style,
            .foregroundColor: fg,
        ]
        if strokeWidth > 0 {
            attrs[.strokeColor] = bg
            attrs[.strokeWidth] = strokeWidth
        }
        return NSAttributedString(string: text, attributes: attrs)
    }

    public static func saveImage(_ image: CGImage, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let ext = url.pathExtension.lowercased()
        let uti: CFString = switch ext {
        case "jpg", "jpeg": "public.jpeg" as CFString
        default: "public.png" as CFString
        }
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, uti, 1, nil) else {
            throw MangaError("출력 이미지를 저장할 수 없습니다: \(url.lastPathComponent)")
        }
        let options: CFDictionary? = (ext == "jpg" || ext == "jpeg")
            ? ([kCGImageDestinationLossyCompressionQuality: 0.92] as CFDictionary)
            : nil
        CGImageDestinationAddImage(dest, image, options)
        guard CGImageDestinationFinalize(dest) else {
            throw MangaError("이미지 인코딩에 실패했습니다: \(url.lastPathComponent)")
        }
    }
}
