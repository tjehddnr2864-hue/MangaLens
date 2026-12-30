import CoreGraphics
import Foundation

/// 한 영역에서 원문을 지우는 데 쓸 조각과, 번역문을 넣을 수 있는 자리.
public struct Erasure: Sendable {
    public enum Method: String, Codable, Sendable { case bubble, flat, pattern, blur, none }
    public var method: Method
    /// 원본 위에 덮을 투명 배경 조각과 그 위치. 지울 글자를 찾지 못했으면 nil.
    public var patch: CGImage?
    public var patchBox: Box
    /// 번역문을 넣을 수 있는 자리. 가로줄마다 [y, 왼쪽 x, 오른쪽 x], 모두 0~1 비율.
    public var spans: [[Double]]
    /// 글자 뒤 배경의 밝기(0~255). 번역문 색을 정할 때 쓴다.
    public var background: Int
    /// 원래 글자 한 자의 크기(px).
    public var glyph: Int
}

/// 여러 영역을 처리하는 동안 원본 픽셀을 들고 있는다.
public final class Eraser {
    private let width: Int, height: Int
    private var rgba: [UInt8]
    private var luma: [UInt8]

    /// 경량 처리에서는 무늬를 찾아 붙이지 않고 단색이나 흐림으로 덮는다.
    private let light: Bool

    public init(_ image: CGImage, light: Bool = false) throws {
        self.light = light
        width = image.width
        height = image.height
        let context = try Raster.context(width: width, height: height)
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let data = context.data else { throw MangaError("이미지를 읽을 수 없습니다.") }
        let bytes = data.assumingMemoryBound(to: UInt8.self), stride = context.bytesPerRow
        rgba = [UInt8](repeating: 0, count: width * height * 4)
        luma = [UInt8](repeating: 0, count: width * height)
        for y in 0..<height {
            for x in 0..<width {
                let s = y * stride + x * 4, d = (y * width + x) * 4
                for c in 0..<4 { rgba[d + c] = bytes[s + c] }
                luma[y * width + x] = UInt8((Int(bytes[s]) * 77 + Int(bytes[s + 1]) * 150 + Int(bytes[s + 2]) * 29) >> 8)
            }
        }
    }

    /// others: 같은 쪽의 다른 글자 상자. 번역문이 이 자리로 넘어가지 않게 한다.
    public func erase(_ region: Region, others: [Box]) -> Erasure {
        if region.detectorClass == .textBubble, let result = bubble(region, others) { return result }
        return free(region, others)
    }

    // MARK: - 말풍선 안

    private func bubble(_ region: Region, _ others: [Box]) -> Erasure? {
        let text = Window(region.textBox, width, height, padding: 0)
        let box = region.bubbleBox?.union(region.textBox) ?? region.textBox
        let area = Window(box, width, height, padding: region.bubbleBox == nil ? max(text.w, text.h) / 4 : 3)

        // 글자 상자에서 가장 흔한 밝기가 말풍선 안쪽 색이다.
        var histogram = [Int](repeating: 0, count: 32)
        text.each { x, y in histogram[Int(luma[y * width + x]) / 8] += 1 }
        let mode = histogram.indices.max { histogram[$0] < histogram[$1] }! * 8 + 4
        let isBackground = { (x: Int, y: Int) in abs(Int(self.luma[y * self.width + x]) - mode) <= 28 }

        var inside = Mask(area)
        var stack: [(Int, Int)] = []
        text.each { x, y in if isBackground(x, y), inside.insert(x, y) { stack.append((x, y)) } }
        guard stack.count * 100 > text.w * text.h * 35 else { return nil } // 말풍선이 아니라 그림 위의 글자
        while let (x, y) = stack.popLast() {
            for (nx, ny) in [(x - 1, y), (x + 1, y), (x, y - 1), (x, y + 1)] where area.contains(nx, ny) && isBackground(nx, ny) {
                if inside.insert(nx, ny) { stack.append((nx, ny)) }
            }
        }

        // 안쪽에 완전히 갇힌 덩어리가 글자다. 가장자리에 닿은 것은 외곽선과 바깥 그림이다.
        let blobs = components(in: area) { x, y in !inside[x, y] }
        let glyph = glyphSize(blobs.filter { !$0.touchesEdge && $0.fraction(in: text) > 0.5 }, fallback: min(text.w, text.h))
        let reach = text.expanded(by: max(6, glyph * 2 / 5), width, height)
        var mask = Mask(area), solid = inside
        for blob in blobs where !blob.touchesEdge {
            for (x, y) in blob.pixels { solid.insert(x, y) }
            if blob.fraction(in: reach) > 0.5 { for (x, y) in blob.pixels { mask.insert(x, y) } }
        }

        // 반투명 말풍선 안에 스크린톤이나 배경 선이 비쳐 flood-fill이 끊긴 경우, 글자 상자 안의 진한 잉크를 추가로 지운다.
        if mode >= 140, let search = text.expanded(by: 6, width, height).intersected(with: area) {
            let tight = text.expanded(by: 2, width, height)
            let missed = components(in: search) { x, y in
                !mask[x, y] && Int(self.luma[y * self.width + x]) < 95
            }
            for blob in missed where !blob.touchesEdge && blob.fraction(in: tight) > 0.65 {
                for (x, y) in blob.pixels {
                    mask.insert(x, y)
                    solid.insert(x, y)
                }
            }
        }
        guard !mask.isEmpty else { return nil }

        let color = medianColor { add in text.each { x, y in if inside[x, y] { add(x, y) } } }
        // 번진 가장자리까지 지우되 외곽선 쪽으로는 넓히지 않는다.
        let safeText = text.expanded(by: 2, width, height)
        let grown = mask.dilated(by: 2) { x, y in solid[x, y] || safeText.contains(x, y) }
        let patch = makePatch(grown) { _, _ in color }
        return Erasure(method: .bubble, patch: patch.image, patchBox: patch.box, spans: spans(solid, text, others),
                       background: mode, glyph: glyph)
    }

    /// 글자 중심을 지나는 안쪽 모양을 가로줄별로 구하고, 외곽선에서 여백을 둔다.
    private func spans(_ solid: Mask, _ text: Window, _ others: [Box]) -> [[Double]] {
        let area = solid.window, cx = text.x + text.w / 2, cy = text.y + text.h / 2
        let blocked = others.map { Window($0, width, height, padding: 4) }.filter { !$0.contains(cx, cy) }
        var rows: [Int: (Int, Int)] = [:]
        func row(_ y: Int, near x: Int) -> (Int, Int)? {
            guard let start = (0..<text.w).lazy.flatMap({ [x - $0, x + $0] }).first(where: { area.contains($0, y) && solid[$0, y] }) else { return nil }
            var left = start, right = start
            while area.contains(left - 1, y), solid[left - 1, y] { left -= 1 }
            while area.contains(right + 1, y), solid[right + 1, y] { right += 1 }
            for other in blocked where y >= other.y && y < other.y + other.h {
                if other.x + other.w / 2 < cx { left = max(left, other.x + other.w) } else { right = min(right, other.x - 1) }
            }
            return right > left ? (left, right) : nil
        }
        for direction in [1, -1] {
            var y = direction == 1 ? cy : cy - 1
            while area.contains(cx, y), let span = row(y, near: cx) { rows[y] = span; y += direction }
        }
        guard let top = rows.keys.min(), let bottom = rows.keys.max() else { return [] }
        let widest = rows.values.map { $0.1 - $0.0 }.max() ?? 0
        let margin = max(3, min(widest, bottom - top) * 6 / 100)
        let step = max(2, (bottom - top) / 60)
        return stride(from: top + margin, through: bottom - margin, by: step).compactMap { y in
            var left = 0, right = width
            for ny in (y - margin)...(y + margin) {
                guard let r = rows[ny] else { return nil }
                left = max(left, r.0)
                right = min(right, r.1)
            }
            left += margin
            right -= margin
            return right - left > 4 ? [unit(y, height), unit(left, width), unit(right, width)] : nil
        }
    }

    // MARK: - 말풍선 밖

    private func free(_ region: Region, _ others: [Box]) -> Erasure {
        let text = Window(region.textBox, width, height, padding: 0)
        let area = text.expanded(by: 24, width, height)
        let inner = text.expanded(by: 4, width, height)

        if let result = plain(region, others, text, area, inner) { return result }

        // 어두운 글자와 밝은 글자 중 글자 모양 덩어리가 많은 쪽을 고른다.
        func strokes(_ test: @escaping (Int) -> Bool) -> [Blob] {
            components(in: area) { x, y in test(Int(self.luma[y * self.width + x])) }
                .filter { !$0.touchesEdge && $0.fraction(in: inner) > 0.8 && $0.pixels.count >= 6 }
        }
        let dark = strokes { $0 < 100 }, light = strokes { $0 > 215 }
        let count = { (blobs: [Blob]) in blobs.reduce(0) { $0 + $1.pixels.count } }
        let useDark = count(dark) * 10 >= count(light) * 4
        // 스크린톤의 작은 점은 글자가 아니다.
        let candidates = useDark ? dark : light
        var glyph = glyphSize(candidates, fallback: min(text.w, text.h))
        var blobs = candidates.filter { max($0.w, $0.h) * 7 > glyph }
        func inkMask(_ list: [Blob]) -> Mask {
            var mask = Mask(area)
            for blob in list { for (x, y) in blob.pixels { mask.insert(x, y) } }
            return mask
        }
        var ink = inkMask(blobs)
        let limit = max(14, (blobs.map { max($0.w, $0.h) }.max() ?? 0) / 4)
        // 테두리를 두른 글자라면, 테두리가 없는 덩어리는 글자에 닿은 그림이다.
        let outlined = blobs.filter { hasHalo($0, dark: useDark) }
        var halo = 0
        if count(outlined) * 2 >= count(blobs) {
            halo = haloWidth(inkMask(outlined), dark: useDark, limit: limit)
            if halo > 0 {
                blobs = outlined
                ink = inkMask(blobs)
                glyph = glyphSize(blobs, fallback: glyph)
            }
        }
        // 거친 획에서 떨어져 나온 부스러기도 함께 지운다.
        let close = ink.dilated(by: 5) { _, _ in true }
        for blob in components(in: area, where: { x, y in useDark ? self.luma[y * self.width + x] < 150 : self.luma[y * self.width + x] > 180 })
        where !blob.touchesEdge && max(blob.w, blob.h) * 3 < max(glyph, 24) {
            if blob.pixels.allSatisfy({ close[$0.0, $0.1] }) { for (x, y) in blob.pixels { ink.insert(x, y) } }
        }
        let spans = freeSpans(region.textBox, others)
        guard !ink.isEmpty else {
            return Erasure(method: .none, patch: nil, patchBox: region.textBox, spans: spans, background: average(text), glyph: glyph)
        }

        let mask = ink.dilated(by: halo == 0 ? 2 : halo + 5) { _, _ in true }
        var output: [Int: (UInt8, UInt8, UInt8)] = [:], methods: [Erasure.Method: Int] = [:]
        let blocked = others.map { Window($0, width, height, padding: 6) }
        for blob in components(in: area, where: { x, y in mask[x, y] }) {
            let method = fill(blob, mask, blocked, &output)
            methods[method, default: 0] += blob.pixels.count
        }
        let patch = makePatch(mask) { x, y in output[y * self.width + x] ?? (255, 255, 255) }
        let shades = output.values.map { Int($0.1) }.sorted()
        return Erasure(method: methods.max { $0.value < $1.value }?.key ?? .none, patch: patch.image, patchBox: patch.box, spans: spans,
                       background: shades.isEmpty ? average(text) : shades[shades.count / 2], glyph: glyph)
    }

    /// 글자 둘레가 넓은 단색이면 말풍선처럼, 배경에 떠 있는 것을 모두 그 색으로 덮는다.
    private func plain(_ region: Region, _ others: [Box], _ text: Window, _ area: Window, _ inner: Window) -> Erasure? {
        var histogram = [Int](repeating: 0, count: 32)
        text.each { x, y in histogram[Int(luma[y * width + x]) / 8] += 1 }
        let mode = histogram.indices.max { histogram[$0] < histogram[$1] }! * 8 + 4
        let isBackground = { (x: Int, y: Int) in abs(Int(self.luma[y * self.width + x]) - mode) <= 20 }
        var edge = 0, matching = 0
        area.each { x, y in
            guard x == area.x || y == area.y || x == area.x + area.w - 1 || y == area.y + area.h - 1 else { return }
            edge += 1
            if isBackground(x, y) { matching += 1 }
        }
        guard matching * 100 > edge * 75 else { return nil }
        let blobs = components(in: area) { x, y in !isBackground(x, y) }.filter { !$0.touchesEdge && $0.fraction(in: inner) > 0.5 }
        guard !blobs.isEmpty else { return nil }
        var ink = Mask(area)
        for blob in blobs { for (x, y) in blob.pixels { ink.insert(x, y) } }
        let color = medianColor { add in text.each { x, y in if isBackground(x, y) { add(x, y) } } }
        let patch = makePatch(ink.dilated(by: 2) { _, _ in true }) { _, _ in color }
        return Erasure(method: .flat, patch: patch.image, patchBox: patch.box, spans: freeSpans(region.textBox, others), background: mode,
                       glyph: glyphSize(blobs, fallback: min(text.w, text.h)))
    }

    private func hasHalo(_ blob: Blob, dark: Bool) -> Bool {
        var own = Mask(Window(Box(Double(blob.x0) / Double(width), Double(blob.y0) / Double(height), Double(blob.x1 + 1) / Double(width), Double(blob.y1 + 1) / Double(height)), width, height, padding: 6))
        for (x, y) in blob.pixels { own.insert(x, y) }
        let near = own.dilated(by: 2) { _, _ in true }, far = own.dilated(by: 4) { _, _ in true }
        var total = 0, halo = 0
        far.window.each { x, y in
            guard far[x, y], !near[x, y] else { return }
            total += 1
            let value = Int(luma[y * width + x])
            if dark ? value > 225 : value < 35 { halo += 1 }
        }
        return total == 0 || halo * 10 >= total * 6
    }

    /// 글자에 두른 반대색 테두리의 두께. 글자에서 멀어지며 테두리 색이 끝나는 곳까지 잰다.
    private func haloWidth(_ ink: Mask, dark: Bool, limit: Int) -> Int {
        var current = ink, width = 0
        for distance in 1...(limit + 2) {
            let next = current.dilated(by: 1) { _, _ in true }
            var total = 0, halo = 0
            next.window.each { x, y in
                guard next[x, y], !current[x, y] else { return }
                total += 1
                let value = Int(luma[y * self.width + x])
                if dark ? value > 235 : value < 25 { halo += 1 }
            }
            current = next
            if distance <= 2 { continue } // 글자 가장자리의 번짐
            if total == 0 || halo * 10 < total * 7 { break }
            width = distance
        }
        // 끝까지 같은 색이면 테두리가 아니라 흰(검은) 배경이다.
        return width >= limit + 2 ? 0 : width
    }

    /// 말풍선 밖 글자는 원래 상자보다 좌우로 15%까지만 넓힌다. 다른 글자와 겹치면 넓히지 않는다.
    /// 세로쓰기 상자는 컷의 위아래 테두리에 닿을 때가 많아 위아래로는 넓히지 않는다.
    private func freeSpans(_ box: Box, _ others: [Box]) -> [[Double]] {
        let dx = box.width * 0.075
        var wide = Box(max(0, box.x0 - dx), box.y0, min(1, box.x1 + dx), box.y1)
        if others.contains(where: { $0.overlap(wide) > 0 && $0 != box }) { wide = box }
        return (0...40).map { [wide.y0 + wide.height * Double($0) / 40, wide.x0, wide.x1] }
    }

    /// 지운 자리 한 덩어리를 채운다. 단색이면 그 색, 무늬면 가장 비슷한 곳을 옮겨 오고, 둘 다 안 되면 부드럽게 잇는다.
    private func fill(_ blob: Blob, _ mask: Mask, _ blocked: [Window], _ output: inout [Int: (UInt8, UInt8, UInt8)]) -> Erasure.Method {
        var hole = Set<Int>()
        for (x, y) in blob.pixels { hole.insert(y * width + x) }
        var ring: [(Int, Int)] = []
        for y in max(0, blob.y0 - 5)...min(height - 1, blob.y1 + 5) {
            for x in max(0, blob.x0 - 5)...min(width - 1, blob.x1 + 5) where !masked(mask, x, y) {
                let near = [(-5, 0), (5, 0), (0, -5), (0, 5), (-3, -3), (3, 3), (-3, 3), (3, -3), (-2, 0), (2, 0), (0, 2), (0, -2)]
                if near.contains(where: { hole.contains((y + $0.1) * width + x + $0.0) }) { ring.append((x, y)) }
            }
        }
        guard ring.count > 8 else { return smooth(blob, mask, &output) }

        let values = ring.map { Double(luma[$0.1 * width + $0.0]) }
        let mean = values.reduce(0, +) / Double(values.count)
        let deviation = (values.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(values.count)).squareRoot()
        if deviation < 7 {
            let color = medianColor { add in ring.forEach { add($0.0, $0.1) } }
            for (x, y) in blob.pixels { output[y * width + x] = color }
            return .flat
        }
        if light { return smooth(blob, mask, &output) }

        // 작은 타일을 주변이 많이 채워진 곳부터 하나씩 메운다. 이미 메운 타일도 다음 타일의 기준이 된다.
        let side = 10, rim = 5
        func known(_ x: Int, _ y: Int) -> Int? {
            guard x >= 0, y >= 0, x < width, y < height else { return nil }
            if masked(mask, x, y) { return output[y * width + x].map { (Int($0.0) * 77 + Int($0.1) * 150 + Int($0.2) * 29) >> 8 } }
            return Int(luma[y * width + x])
        }
        func source(_ x: Int, _ y: Int) -> Bool { usable(x, y, mask) && !blocked.contains { $0.contains(x, y) } }
        var tiles: [Int: [(Int, Int)]] = [:]
        for (x, y) in blob.pixels { tiles[(y / side) * width + x / side, default: []].append((x, y)) }
        let reach = min(160, max(70, min(blob.w, blob.h) * 2))
        // 찾는 동안 수백만 번 물으므로, 베껴 와도 되는 자리를 미리 표로 만든다.
        var allowed = [Bool](repeating: false, count: width * height)
        let xs = blob.pixels.map(\.0), ys = blob.pixels.map(\.1), margin = reach + side + rim + 3
        for y in max(0, ys.min()! - margin)...min(height - 1, ys.max()! + margin) {
            for x in max(0, xs.min()! - margin)...min(width - 1, xs.max()! + margin) { allowed[y * width + x] = source(x, y) }
        }
        var copied = 0
        func rimPixels(_ key: Int) -> [(Int, Int)] {
            let tx = key % width * side, ty = key / width * side
            var result: [(Int, Int)] = []
            for y in stride(from: ty - rim, to: ty + side + rim, by: 1) { for x in stride(from: tx - rim, to: tx + side + rim, by: 1) where known(x, y) != nil {
                result.append((x, y))
            } }
            return result
        }
        // 타일을 메우면 바로 옆 타일의 둘레만 달라진다.
        var counts = tiles.keys.reduce(into: [Int: Int]()) { $0[$1] = rimPixels($1).count }
        while let key = counts.max(by: { $0.value != $1.value ? $0.value < $1.value : $0.key < $1.key })?.key, let pixels = tiles[key] {
            tiles[key] = nil
            counts[key] = nil
            defer {
                for dy in -1...1 { for dx in -1...1 {
                    let near = key + dy * width + dx
                    if tiles[near] != nil { counts[near] = rimPixels(near).count }
                } }
            }
            let around = rimPixels(key)
            let samples = thin(around, to: 120).map { ($0.0, $0.1, known($0.0, $0.1)!) }
            typealias Match = (cost: Double, dx: Int, dy: Int)
            // 화면 밖을 가리키지 않는 이동 범위
            let all = samples.map { ($0.0, $0.1) } + pixels
            let left = all.map(\.0).min()!, right = all.map(\.0).max()!, top = all.map(\.1).min()!, bottom = all.map(\.1).max()!
            let offsets = samples.map { $0.1 * width + $0.0 }, values = samples.map(\.2), targets = pixels.map { $0.1 * width + $0.0 }
            func attempt(_ dx: Int, _ dy: Int, _ best: inout Match) {
                guard left + dx >= 0, right + dx < width, top + dy >= 0, bottom + dy < height else { return }
                let shift = dy * width + dx, scale = Double(offsets.count)
                let near = Double(abs(dx) + abs(dy)) * 0.02 * scale // 비슷하면 가까운 곳
                let limit = best.cost * scale
                var sum = 0
                for i in offsets.indices {
                    let at = offsets[i] + shift
                    if !allowed[at] || near + Double(sum) >= limit { return }
                    sum += abs(Int(luma[at]) - values[i])
                }
                let cost = near + Double(sum)
                guard cost < limit, targets.allSatisfy({ allowed[$0 + shift] }) else { return }
                best = (cost / scale, dx, dy)
            }
            var best: Match = (.infinity, 0, 0)
            if samples.count >= 20 {
                // 찾는 범위를 위아래로 나눠 동시에 본다. 앞 조각을 우선하므로 결과는 차례로 찾을 때와 같다.
                let rows = Array(stride(from: -reach, through: reach, by: 3)), parts = 8
                var found = [Match](repeating: best, count: parts)
                found.withUnsafeMutableBufferPointer { buffer in
                    nonisolated(unsafe) let buffer = buffer
                    DispatchQueue.concurrentPerform(iterations: parts) { part in
                        var local: Match = (.infinity, 0, 0)
                        for dy in rows[(rows.count * part / parts)..<(rows.count * (part + 1) / parts)] {
                            for dx in stride(from: -reach, through: reach, by: 3) { attempt(dx, dy, &local) }
                        }
                        buffer[part] = local
                    }
                }
                for match in found where match.cost < best.cost { best = match }
                let (cx, cy) = (best.dx, best.dy)
                if best.cost.isFinite { for dy in -2...2 { for dx in -2...2 { attempt(cx + dx, cy + dy, &best) } } }
            }
            if best.cost < 45 {
                for (x, y) in pixels {
                    let s = ((y + best.dy) * width + x + best.dx) * 4
                    output[y * width + x] = (rgba[s], rgba[s + 1], rgba[s + 2])
                }
                copied += pixels.count
            } else {
                var part = Blob(pixels[0].0, pixels[0].1)
                part.pixels = pixels
                _ = smooth(part, mask, &output)
            }
        }
        return copied * 2 >= blob.pixels.count ? .pattern : .blur
    }

    /// 가장자리부터 안쪽으로 주변 색의 평균을 이어 나간다.
    private func smooth(_ blob: Blob, _ mask: Mask, _ output: inout [Int: (UInt8, UInt8, UInt8)]) -> Erasure.Method {
        var remaining = blob.pixels
        while !remaining.isEmpty {
            var next: [(Int, Int)] = [], done: [(Int, (UInt8, UInt8, UInt8))] = []
            for (x, y) in remaining {
                var sum = (0, 0, 0), n = 0
                for dy in -3...3 { for dx in -3...3 {
                    let nx = x + dx, ny = y + dy
                    guard nx >= 0, ny >= 0, nx < width, ny < height else { continue }
                    if let c = output[ny * width + nx] { sum = (sum.0 + Int(c.0), sum.1 + Int(c.1), sum.2 + Int(c.2)); n += 1 }
                    else if !masked(mask, nx, ny) {
                        let s = (ny * width + nx) * 4
                        sum = (sum.0 + Int(rgba[s]), sum.1 + Int(rgba[s + 1]), sum.2 + Int(rgba[s + 2])); n += 1
                    }
                } }
                if n >= 6 { done.append((y * width + x, (UInt8(sum.0 / n), UInt8(sum.1 / n), UInt8(sum.2 / n)))) } else { next.append((x, y)) }
            }
            if done.isEmpty { for (x, y) in next { output[y * width + x] = (255, 255, 255) }; break }
            for (i, c) in done { output[i] = c }
            remaining = next
        }
        return .blur
    }

    // MARK: - 보조

    private func masked(_ mask: Mask, _ x: Int, _ y: Int) -> Bool { mask.window.contains(x, y) && mask[x, y] }
    private func usable(_ x: Int, _ y: Int, _ mask: Mask) -> Bool { x >= 0 && y >= 0 && x < width && y < height && !masked(mask, x, y) }
    private func unit(_ value: Int, _ size: Int) -> Double { (Double(value) / Double(size) * 100_000).rounded() / 100_000 }

    private func thin(_ points: [(Int, Int)], to limit: Int) -> [(Int, Int)] {
        points.count <= limit ? points : (0..<limit).map { points[$0 * points.count / limit] }
    }

    private func average(_ window: Window) -> Int {
        var sum = 0
        window.each { x, y in sum += Int(luma[y * width + x]) }
        return sum / max(1, window.w * window.h)
    }

    private func glyphSize(_ blobs: [Blob], fallback: Int) -> Int {
        // 획이 떨어진 한자나 작은 가나가 섞이므로 큰 쪽 값을 쓴다.
        let sizes = blobs.map { max($0.w, $0.h) }.sorted()
        return sizes.isEmpty ? fallback : max(8, sizes[min(sizes.count - 1, sizes.count * 9 / 10)])
    }

    private func medianColor(_ visit: ((Int, Int) -> Void) -> Void) -> (UInt8, UInt8, UInt8) {
        var channels = [[UInt8]](repeating: [], count: 3)
        visit { x, y in for c in 0..<3 { channels[c].append(rgba[(y * width + x) * 4 + c]) } }
        let m = channels.map { $0.isEmpty ? 255 : $0.sorted()[$0.count / 2] }
        return (m[0], m[1], m[2])
    }

    private func components(in area: Window, where test: (Int, Int) -> Bool) -> [Blob] {
        var seen = Mask(area), blobs: [Blob] = []
        area.each { x, y in
            guard test(x, y), seen.insert(x, y) else { return }
            var blob = Blob(x, y), stack = [(x, y)]
            while let (px, py) = stack.popLast() {
                blob.add(px, py, area)
                for dy in -1...1 { for dx in -1...1 {
                    let nx = px + dx, ny = py + dy
                    if area.contains(nx, ny), !seen[nx, ny], test(nx, ny) { seen.insert(nx, ny); stack.append((nx, ny)) }
                } }
            }
            blobs.append(blob)
        }
        return blobs
    }

    private func makePatch(_ mask: Mask, _ color: (Int, Int) -> (UInt8, UInt8, UInt8)) -> (image: CGImage?, box: Box) {
        var x0 = Int.max, y0 = Int.max, x1 = 0, y1 = 0
        mask.window.each { x, y in if mask[x, y] { x0 = min(x0, x); y0 = min(y0, y); x1 = max(x1, x); y1 = max(y1, y) } }
        let w = x1 - x0 + 1, h = y1 - y0 + 1
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        for y in 0..<h { for x in 0..<w where mask[x + x0, y + y0] {
            let c = color(x + x0, y + y0), d = (y * w + x) * 4
            (bytes[d], bytes[d + 1], bytes[d + 2], bytes[d + 3]) = (c.0, c.1, c.2, 255)
        } }
        let image = CGDataProvider(data: Data(bytes) as CFData).flatMap {
            CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                    bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue), provider: $0, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
        }
        return (image, Box(Double(x0) / Double(width), Double(y0) / Double(height), Double(x1 + 1) / Double(width), Double(y1 + 1) / Double(height)))
    }
}

/// 이미지 안의 정수 좌표 사각형.
struct Window {
    var x, y, w, h: Int

    init(_ box: Box, _ width: Int, _ height: Int, padding: Int) {
        let x0 = max(0, Int(box.x0 * Double(width)) - padding), y0 = max(0, Int(box.y0 * Double(height)) - padding)
        self.init(x: x0, y: y0, x1: min(width, Int((box.x1 * Double(width)).rounded(.up)) + padding),
                  y1: min(height, Int((box.y1 * Double(height)).rounded(.up)) + padding))
    }

    private init(x: Int, y: Int, x1: Int, y1: Int) { (self.x, self.y, w, h) = (x, y, max(1, x1 - x), max(1, y1 - y)) }

    func expanded(by n: Int, _ width: Int, _ height: Int) -> Window {
        Window(x: max(0, x - n), y: max(0, y - n), x1: min(width, x + w + n), y1: min(height, y + h + n))
    }

    func intersected(with other: Window) -> Window? {
        let nx0 = max(x, other.x), ny0 = max(y, other.y)
        let nx1 = min(x + w, other.x + other.w), ny1 = min(y + h, other.y + other.h)
        guard nx1 > nx0, ny1 > ny0 else { return nil }
        return Window(x: nx0, y: ny0, x1: nx1, y1: ny1)
    }

    func contains(_ px: Int, _ py: Int) -> Bool { px >= x && py >= y && px < x + w && py < y + h }
    func each(_ body: (Int, Int) -> Void) { for py in y..<(y + h) { for px in x..<(x + w) { body(px, py) } } }
}

struct Mask {
    let window: Window
    private var bits: [Bool]
    private(set) var isEmpty = true

    init(_ window: Window) {
        self.window = window
        bits = [Bool](repeating: false, count: window.w * window.h)
    }

    subscript(x: Int, y: Int) -> Bool {
        guard window.contains(x, y) else { return false }
        return bits[(y - window.y) * window.w + x - window.x]
    }

    @discardableResult mutating func insert(_ x: Int, _ y: Int) -> Bool {
        guard window.contains(x, y) else { return false }
        let i = (y - window.y) * window.w + x - window.x
        if bits[i] { return false }
        bits[i] = true
        isEmpty = false
        return true
    }

    func dilated(by radius: Int, where allowed: (Int, Int) -> Bool) -> Mask {
        var result = self
        window.each { x, y in
            guard self[x, y] else { return }
            for dy in -radius...radius { for dx in -radius...radius where dx * dx + dy * dy <= radius * radius + 1 {
                if window.contains(x + dx, y + dy), allowed(x + dx, y + dy) { result.insert(x + dx, y + dy) }
            } }
        }
        return result
    }
}

struct Blob {
    var pixels: [(Int, Int)] = [], touchesEdge = false
    var x0, y0, x1, y1: Int
    var w: Int { x1 - x0 + 1 }
    var h: Int { y1 - y0 + 1 }

    init(_ x: Int, _ y: Int) { (x0, y0, x1, y1) = (x, y, x, y) }

    mutating func add(_ x: Int, _ y: Int, _ area: Window) {
        pixels.append((x, y))
        (x0, y0, x1, y1) = (min(x0, x), min(y0, y), max(x1, x), max(y1, y))
        if x == area.x || y == area.y || x == area.x + area.w - 1 || y == area.y + area.h - 1 { touchesEdge = true }
    }

    func fraction(in window: Window) -> Double {
        Double(pixels.lazy.filter { window.contains($0.0, $0.1) }.count) / Double(pixels.count)
    }
}
