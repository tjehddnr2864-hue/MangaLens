/// 검출 결과 정리와 읽는 순서.
public enum Layout {
    /// 같은 글자를 두 번 잡은 상자를 점수가 높은 쪽으로 합친다. 말풍선과 글자는 서로 합치지 않는다.
    public static func deduplicate(_ detections: [Detection]) -> [Detection] {
        var kept: [Detection] = []
        for candidate in detections.sorted(by: { $0.score > $1.score }) {
            let duplicate = kept.contains {
                ($0.kind == .bubble) == (candidate.kind == .bubble)
                    && ($0.box.iou(candidate.box) > 0.5 || (candidate.kind != .bubble && $0.box.containment(candidate.box) > 0.8))
            }
            if !duplicate { kept.append(candidate) }
        }
        return kept
    }

    /// 글자의 중심을 품은 말풍선 중 가장 작은 것.
    public static func bubble(for text: Box, in bubbles: [Box]) -> Box? {
        bubbles.filter { $0.contains(x: text.midX, y: text.midY) }.min { $0.area < $1.area }
    }

    /// 일본 만화의 읽는 순서(위에서 아래, 오른쪽에서 왼쪽).
    /// 가로 빈틈으로 단을 나누고, 나눌 수 없으면 세로 빈틈으로 나눠 오른쪽부터 읽는다.
    public static func readingOrder(_ boxes: [Box]) -> [Int] { order(Array(boxes.indices), boxes) }

    /// 약한 후보(대부분 효과음)는 단 사이의 빈틈을 메워 순서를 뒤섞는다.
    /// 확실한 글자만으로 순서를 정하고, 약한 후보는 가장 가까운 글자의 앞이나 뒤에 끼운다.
    public static func readingOrder(_ boxes: [Box], weak: Set<Int>) -> [Int] {
        let strong = boxes.indices.filter { !weak.contains($0) }
        guard !strong.isEmpty else { return readingOrder(boxes) }
        let base = order(strong, boxes)
        var before: [Int: [Int]] = [:], after: [Int: [Int]] = [:]
        for w in boxes.indices where weak.contains(w) {
            let box = boxes[w]
            func gap(_ i: Int) -> Double {
                let dx = max(0, max(boxes[i].x0 - box.x1, box.x0 - boxes[i].x1)), dy = max(0, max(boxes[i].y0 - box.y1, box.y0 - boxes[i].y1))
                return dx * dx + dy * dy
            }
            let near = base.min { gap($0) < gap($1) }!
            if box.midY < boxes[near].y0 || box.midX > boxes[near].x1 { before[near, default: []].append(w) } else { after[near, default: []].append(w) }
        }
        return base.flatMap { (before[$0] ?? []) + [$0] + (after[$0] ?? []) }
    }

    private static func order(_ items: [Int], _ boxes: [Box]) -> [Int] {
        guard items.count > 1 else { return items }
        let rows = split(items, start: { boxes[$0].y0 }, end: { boxes[$0].y1 })
        if rows.count > 1 { return rows.flatMap { order($0, boxes) } }
        let columns = split(items, start: { boxes[$0].x0 }, end: { boxes[$0].x1 })
        if columns.count > 1 { return columns.reversed().flatMap { order($0, boxes) } }
        return items.sorted { (boxes[$0].y0 - boxes[$0].x1) < (boxes[$1].y0 - boxes[$1].x1) }
    }

    private static func split(_ items: [Int], start: (Int) -> Double, end: (Int) -> Double) -> [[Int]] {
        var groups: [[Int]] = [], reach = -Double.infinity
        for item in items.sorted(by: { start($0) < start($1) }) {
            if groups.isEmpty || start(item) > reach { groups.append([item]) } else { groups[groups.count - 1].append(item) }
            reach = max(reach, end(item))
        }
        return groups
    }

    /// 세로로 긴 이미지(웹툰)를 겹치게 자른 구간. 검출 모델은 정사각형으로 줄여 보기 때문에 필요하다.
    public static func tiles(width: Int, height: Int, overlap: Int = 200) -> [Range<Int>] {
        guard Double(height) > Double(width) * 2.2 else { return [0..<height] }
        let length = max(Int(Double(width) * 1.5), overlap * 2)
        var result: [Range<Int>] = [], top = 0
        while true {
            let bottom = min(top + length, height)
            result.append(top..<bottom)
            if bottom == height { return result }
            top = bottom - overlap
        }
    }
}
