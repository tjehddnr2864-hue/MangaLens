import CoreGraphics
import Testing
@testable import MangaCore

private let side = 400

/// 회색 배경에 검은 외곽선의 흰 말풍선을 그리고, draw로 글자를 더한다. 좌표는 왼쪽 위가 원점이다.
private func scene(bubble: Bool, _ draw: (CGContext) -> Void) throws -> CGImage {
    let context = try Raster.context(width: side, height: side)
    context.translateBy(x: 0, y: CGFloat(side))
    context.scaleBy(x: 1, y: -1)
    context.setFillColor(CGColor(gray: 0.6, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: side, height: side))
    if bubble {
        let oval = CGRect(x: 100, y: 60, width: 200, height: 280)
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fillEllipse(in: oval)
        context.setStrokeColor(CGColor(gray: 0, alpha: 1))
        context.setLineWidth(4)
        context.strokeEllipse(in: oval)
    }
    draw(context)
    return context.makeImage()!
}

private func region(_ kind: DetectorClass, bubble: Box?) -> Region {
    Region(id: "r01", order: 1, kind: .speech, detectorClass: kind, score: 0.9, textBox: Box(0.45, 0.35, 0.55, 0.65), bubbleBox: bubble,
           reading: .confirmed, source: "", documentsText: "", analyzerText: "", weak: false, needsVision: false)
}

private func glyphs(_ context: CGContext, _ gray: CGFloat, grow: CGFloat = 0) {
    context.setFillColor(CGColor(gray: gray, alpha: 1))
    for y in [150, 190, 230] { context.fill(CGRect(x: 187, y: CGFloat(y), width: 26, height: 26).insetBy(dx: -grow, dy: -grow)) }
}

/// 조각을 얹은 뒤의 밝기.
private func shade(_ image: CGImage, _ erasure: Erasure, at points: [(Int, Int)]) throws -> [Int] {
    let context = try Raster.context(width: side, height: side)
    context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
    if let patch = erasure.patch {
        var box = erasure.patchBox.pixels(width: side, height: side)
        box.origin.y = CGFloat(side) - box.maxY
        context.draw(patch, in: box)
    }
    let bytes = context.data!.assumingMemoryBound(to: UInt8.self)
    return points.map { Int(bytes[$0.1 * context.bytesPerRow + $0.0 * 4]) }
}

@Test func bubbleTextIsErasedAndOutlineStays() throws {
    let image = try scene(bubble: true) { glyphs($0, 0) }
    let result = try Eraser(image).erase(region(.textBubble, bubble: Box(0.24, 0.14, 0.76, 0.86)), others: [])
    #expect(result.method == .bubble)
    let values = try shade(image, result, at: [(200, 163), (200, 203), (200, 60), (100, 200)])
    #expect(values[0] > 250 && values[1] > 250) // 글자
    #expect(values[2] < 60 && values[3] < 60) // 외곽선
    // 배치할 자리는 글자 상자(폭 40px)보다 훨씬 넓고 말풍선을 벗어나지 않는다.
    let middle = try #require(result.spans.min { abs($0[0] - 0.5) < abs($1[0] - 0.5) })
    #expect(middle[1] > 0.25 && middle[1] < 0.32 && middle[2] < 0.75 && middle[2] > 0.68)
}

@Test func outlinedTextOnArtTakesItsHaloAway() throws {
    let image = try scene(bubble: false) { context in
        context.setFillColor(CGColor(gray: 0.3, alpha: 1)) // 무늬
        for x in stride(from: 0, to: side, by: 8) { context.fill(CGRect(x: x, y: 0, width: 4, height: side)) }
        glyphs(context, 1, grow: 6)
        glyphs(context, 0)
    }
    let result = try Eraser(image).erase(region(.textFree, bubble: nil), others: [])
    let row = try shade(image, result, at: (170..<230).map { ($0, 163) })
    #expect(row.allSatisfy { $0 > 40 && $0 < 200 }) // 검은 글자도 흰 테두리도 남지 않는다.
    #expect(row.contains { $0 < 100 } && row.contains { $0 > 130 }) // 무늬는 이어진다.
}

@Test func semiTransparentBubbleWithLineStillErasesGlyphs() throws {
    let image = try scene(bubble: true) { context in
        // 반투명 말풍선을 가로지르는 배경선(회색)
        context.setStrokeColor(CGColor(gray: 0.65, alpha: 1))
        context.setLineWidth(6)
        context.move(to: CGPoint(x: 110, y: 120))
        context.addLine(to: CGPoint(x: 290, y: 280))
        context.strokePath()
        // 그 위에 검은 글자
        glyphs(context, 0)
    }
    let result = try Eraser(image).erase(region(.textBubble, bubble: Box(0.24, 0.14, 0.76, 0.86)), others: [])
    #expect(result.method == .bubble)
    let values = try shade(image, result, at: [(200, 163), (200, 203), (200, 243)])
    #expect(values.allSatisfy { $0 > 220 }) // 배경선과 겹친 글자도 모두 지워진다.
}

@Test func textBoxExtendingOutsideBubbleBoxDoesNotCrash() throws {
    let image = try scene(bubble: true) { glyphs($0, 0) }
    // textBox가 bubbleBox보다 바깥으로 크게 삐져나온 비정상 검출 결과에서도 인덱스 범위 초과로 종료되지 않아야 한다.
    let overhanging = Region(
        id: "r01", order: 1, kind: .speech, detectorClass: .textBubble, score: 0.9,
        textBox: Box(0.10, 0.05, 0.90, 0.95),
        bubbleBox: Box(0.30, 0.25, 0.70, 0.75),
        reading: .confirmed, source: "テスト", documentsText: "テスト", analyzerText: "テスト", weak: false, needsVision: false
    )
    let result = try Eraser(image).erase(overhanging, others: [])
    #expect(result.patch != nil)
}
