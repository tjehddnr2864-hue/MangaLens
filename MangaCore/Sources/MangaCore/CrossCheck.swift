import Foundation

public enum CrossCheck {
    /// 비교용으로만 쓴다. 공백, 문장부호, 전각·반각, 물결표 표기 차이를 없앤다.
    /// 세로로 놓인 말줄임표는 "：", "•", "・" 등으로 읽히므로 모두 무시한다.
    public static func normalize(_ text: String) -> String {
        let ignored = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "・·•.。、,…‥|\\:"))
        var result = String.UnicodeScalarView()
        for scalar in text.precomposedStringWithCompatibilityMapping.unicodeScalars where !ignored.contains(scalar) {
            let unified: Unicode.Scalar = scalar == "\u{301C}" ? "~" : scalar
            if unified == "~", result.last == "~" { continue }
            result.append(unified)
        }
        return String(result)
    }

    /// 대사로 볼 만한 글자인지. 효과음은 대부분 가타카나이므로 히라가나가 두 자 이상이어야 한다.
    /// 자동 인식이면 다른 언어의 글도 받되, 효과음을 거르기 위해 글자가 네 자 이상이어야 한다.
    public static func looksLikeDialogue(_ text: String, language: SourceLanguage = .japanese) -> Bool {
        if language == .automatic {
            let others = text.unicodeScalars.filter { $0.properties.isAlphabetic && !(0x3041...0x30FF).contains($0.value) }
            if others.count >= 4 { return true }
        }
        return text.unicodeScalars.filter { (0x3041...0x3096).contains($0.value) }.count >= 2
    }

    /// 그림에는 있는데 문서 OCR이 읽지 않은 세로줄이 있는지. 두 OCR이 같은 줄을 함께 빠뜨린 경우를 잡는다.
    public static func hasMissedColumn(_ columns: [ClosedRange<Double>], lines: [Box]) -> Bool {
        guard let main = columns.map({ $0.upperBound - $0.lowerBound }).max() else { return false }
        return columns.contains { column in
            let width = column.upperBound - column.lowerBound, middle = (column.lowerBound + column.upperBound) / 2
            return width > main * 0.6 && !lines.contains { $0.x0 <= middle && middle <= $0.x1 }
        }
    }

    /// missedColumn이 true면 두 답이 같아도 확정하지 않는다.
    public static func resolve(documents: String, analyzer: String, missedColumn: Bool = false) -> (text: String, reading: Reading) {
        let a = normalize(documents), b = normalize(analyzer)
        // 시험에서 말풍선 정답률이 더 높았던 ImageAnalyzer의 글자를 우선한다.
        let text = (b.isEmpty ? documents : analyzer).components(separatedBy: .newlines)
        if a.isEmpty && b.isEmpty { return ("", .unread) }
        return (AppleOCR.joinLines(text), a == b && !missedColumn ? .confirmed : .disputed)
    }
}
