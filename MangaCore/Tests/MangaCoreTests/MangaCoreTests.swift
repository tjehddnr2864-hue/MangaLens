import CoreGraphics
import Testing
@testable import MangaCore

@Test func agreementIgnoresLineBreaksAndPunctuation() {
    let r = CrossCheck.resolve(documents: "明日の朝駅で待ってる", analyzer: "明日の朝\n駅で待ってる。")
    #expect(r.reading == .confirmed)
    #expect(r.text == "明日の朝駅で待ってる。")
    #expect(CrossCheck.resolve(documents: "え?", analyzer: "え？").reading == .confirmed)
}

@Test func disagreementAndMissingTextAreKept() {
    #expect(CrossCheck.resolve(documents: "今行く", analyzer: "うん\n今行く").reading == .disputed)
    #expect(CrossCheck.resolve(documents: "今行く", analyzer: "").text == "今行く")
    #expect(CrossCheck.resolve(documents: "", analyzer: " ").reading == .unread)
}

@Test func readsTopRowFirstThenRightToLeft() {
    let boxes = [Box(0.1, 0.1, 0.2, 0.2), Box(0.7, 0.12, 0.8, 0.25), Box(0.5, 0.6, 0.6, 0.7)]
    #expect(Layout.readingOrder(boxes) == [1, 0, 2])
}

@Test func duplicatesMergeButBubbleStays() {
    let box = Box(0.1, 0.1, 0.3, 0.3)
    let kept = Layout.deduplicate([
        Detection(kind: .textFree, box: box, score: 0.5), Detection(kind: .textBubble, box: box, score: 0.9),
        Detection(kind: .bubble, box: box, score: 0.8),
    ])
    #expect(kept.map(\.kind) == [.textBubble, .bubble])
}

@Test func tallImagesAreCutWithOverlap() {
    #expect(Layout.tiles(width: 1000, height: 1500) == [0..<1500])
    let tiles = Layout.tiles(width: 800, height: 5000)
    #expect(tiles.first?.lowerBound == 0 && tiles.last?.upperBound == 5000)
    #expect(zip(tiles, tiles.dropFirst()).allSatisfy { $0.upperBound - $1.lowerBound == 200 })
}

/// 폭 20의 본문 줄 하나와, gap만큼 떨어진 폭 w의 오른쪽 줄을 만든다.
private func page(sideWidth w: Int, gap: Int) -> [[Bool]] {
    (0..<100).map { y in (0..<60).map { x in
        (5..<25).contains(x) && y % 22 < 20 || (25 + gap..<25 + gap + w).contains(x) && y % 11 < 9 && y < 44
    } }
}

@Test func furiganaIsFoundOnlyWhenNarrowAndClose() {
    #expect(Furigana.columns(ink: page(sideWidth: 9, gap: 2)) == [27..<36])
    #expect(Furigana.columns(ink: page(sideWidth: 3, gap: 2)).isEmpty) // "……"
    #expect(Furigana.columns(ink: page(sideWidth: 9, gap: 12)).isEmpty) // 떨어진 줄
    #expect(Furigana.columns(ink: page(sideWidth: 18, gap: 2)).isEmpty) // 본문
}

@Test func documentLinesJoinRightToLeftWithoutFurigana() {
    let lines = [
        AppleOCR.Line(text: "じゃないか", box: Box(0.10, 0.1, 0.13, 0.4)),
        AppleOCR.Line(text: "約束した", box: Box(0.15, 0.1, 0.18, 0.35)),
        AppleOCR.Line(text: "やくそく", box: Box(0.185, 0.1, 0.197, 0.2)),
        AppleOCR.Line(text: "外", box: Box(0.6, 0.6, 0.63, 0.7)),
    ]
    #expect(AppleOCR.assign(lines, to: [Box(0.09, 0.09, 0.2, 0.41)]).map(AppleOCR.join) == ["約束したじゃないか"])
}

/// 외곽선이 양 끝 줄에 붙어 폭이 부풀면 가운데 본문 줄이 후리가나로 오인되던 문제.
@Test func outlineIsRemovedSoMiddleColumnSurvives() {
    var ink = (0..<100).map { y in (0..<100).map { x in
        [10..<30, 40..<60, 70..<90].contains { $0.contains(x) } && (10..<90).contains(y) && y % 22 < 20
    } }
    let text = ink
    for i in 0..<8 { ink[7 - i][i] = true; ink[7 - i][99 - i] = true } // 모서리를 지나는 호
    for (x, y) in Outline.pixels(ink: ink) { ink[y][x] = false }
    #expect(ink == text)
    #expect(Furigana.columns(ink: ink).isEmpty)
}

@Test func lineReadTwiceInTileOverlapIsKeptOnce() {
    let whole = AppleOCR.Line(text: "約束した", box: Box(0.1, 0.10, 0.13, 0.20))
    let cut = AppleOCR.Line(text: "束した", box: Box(0.1, 0.13, 0.13, 0.20))
    let other = AppleOCR.Line(text: "待って", box: Box(0.2, 0.10, 0.23, 0.20))
    #expect(Set(AppleOCR.mergeOverlaps([cut, whole, other]).map(\.text)) == ["約束した", "待って"])
}

@Test func waveDashAndVerticalEllipsisDoNotCauseDisputes() {
    #expect(CrossCheck.resolve(documents: "ウチが悪いし", analyzer: "ウチが悪いし\n：").reading == .confirmed)
    #expect(CrossCheck.normalize("えぇ～〜") == CrossCheck.normalize("えぇ〜〜〜"))
    #expect(CrossCheck.normalize("ええ〜") != CrossCheck.normalize("えぇ〜"))
}

/// 두 OCR이 "こ……" 줄을 함께 빠뜨려 틀린 답이 확정되던 문제.
@Test func columnMissedByBothIsNotConfirmed() {
    let columns = [0.10...0.13, 0.15...0.18, 0.20...0.23], dots = 0.25...0.255
    let lines = [Box(0.10, 0.1, 0.13, 0.4), Box(0.15, 0.1, 0.18, 0.4)]
    #expect(CrossCheck.hasMissedColumn(columns, lines: lines))
    #expect(!CrossCheck.hasMissedColumn(Array(columns.prefix(2)) + [dots], lines: lines))
    #expect(CrossCheck.resolve(documents: "田中は", analyzer: "田中は", missedColumn: true).reading == .disputed)
}

@Test func weakCandidatesNeedHiragana() {
    #expect(CrossCheck.looksLikeDialogue("つーか"))
    #expect(!CrossCheck.looksLikeDialogue("ドキ・・"))
}

@Test func resizeNeverMakesGlyphsUnreadable() {
    #expect(Sheet.Sizing("75%") == .percent(75) && Sheet.Sizing("1536px") == .maxEdge(1536) && Sheet.Sizing("0%") == nil)
    #expect(Sheet.scale(.maxEdge(1000), longEdge: 2000, glyphPixels: 40) == (0.5, false))
    #expect(Sheet.scale(.percent(25), longEdge: 2000, glyphPixels: 32) == (0.5, true))
    #expect(Sheet.scale(.percent(50), longEdge: 2000, glyphPixels: 10) == (1, true))
    #expect(Sheet.scale(.maxEdge(4000), longEdge: 2000, glyphPixels: 40) == (1, false))
}

@Test func sheetTilesDoNotOverlap() {
    let sizes = [CGSize(width: 300, height: 200), CGSize(width: 900, height: 100), CGSize(width: 200, height: 400)]
    let (frames, size) = Sheet.pack(sizes, maxWidth: 1000, gap: 10)
    for (i, a) in frames.enumerated() {
        #expect(CGRect(origin: .zero, size: size).contains(a))
        for b in frames[(i + 1)...] { #expect(!a.intersects(b)) }
    }
}

/// 두 단에 걸친 효과음 때문에 아래 단의 대사가 먼저 나오던 문제.
@Test func weakSoundEffectDoesNotScrambleOrder() {
    let boxes = [Box(0.7, 0.5, 0.8, 0.6), Box(0.3, 0.3, 0.4, 0.4), Box(0.8, 0.3, 0.9, 0.4), Box(0.2, 0.35, 0.25, 0.7), Box(0.41, 0.24, 0.44, 0.29)]
    #expect(Layout.readingOrder(boxes, weak: [3, 4]).filter { $0 < 3 } == [2, 1, 0])
    let order = Layout.readingOrder(boxes, weak: [3, 4])
    #expect(order.count == 5 && order.firstIndex(of: 4)! < order.firstIndex(of: 1)!)
}
