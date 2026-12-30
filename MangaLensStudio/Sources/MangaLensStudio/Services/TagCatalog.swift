import Foundation

public struct TagEntry: Identifiable, Hashable, Sendable {
    public var id: String { ko }
    public var ko: String
    public var en: String
    public var category: String

    public init(ko: String, en: String, category: String) {
        self.ko = ko
        self.en = en
        self.category = category
    }
}

public struct TagSuggestion: Identifiable, Hashable, Sendable {
    public var id: String { value }
    public var value: String
    public var alias: String?
    public var category: String

    public init(value: String, alias: String? = nil, category: String) {
        self.value = value
        self.alias = alias
        self.category = category
    }
}

/// 만화·동인지·웹툰 분류용 내장 한/영 태그 사전 및 자동완성 검색기.
public enum TagCatalog {
    public static let builtIn: [TagEntry] = [
        // 형식
        TagEntry(ko: "단편", en: "oneshot", category: "형식"),
        TagEntry(ko: "장편", en: "series", category: "형식"),
        TagEntry(ko: "풀컬러", en: "full color", category: "형식"),
        TagEntry(ko: "흑백", en: "monochrome", category: "형식"),
        TagEntry(ko: "웹툰", en: "webtoon", category: "형식"),
        TagEntry(ko: "4컷", en: "yonkoma", category: "형식"),
        TagEntry(ko: "동인지", en: "doujinshi", category: "형식"),
        TagEntry(ko: "오리지널", en: "original", category: "형식"),
        TagEntry(ko: "앤솔로지", en: "anthology", category: "형식"),
        TagEntry(ko: "일러스트집", en: "artbook", category: "형식"),
        TagEntry(ko: "모자이크 없음", en: "uncensored", category: "형식"),
        TagEntry(ko: "한국어 번역", en: "korean", category: "형식"),
        TagEntry(ko: "일본어 원서", en: "japanese", category: "형식"),

        // 장르
        TagEntry(ko: "판타지", en: "fantasy", category: "장르"),
        TagEntry(ko: "로맨스", en: "romance", category: "장르"),
        TagEntry(ko: "순애", en: "vanilla", category: "장르"),
        TagEntry(ko: "코미디", en: "comedy", category: "장르"),
        TagEntry(ko: "액션", en: "action", category: "장르"),
        TagEntry(ko: "일상", en: "slice of life", category: "장르"),
        TagEntry(ko: "드라마", en: "drama", category: "장르"),
        TagEntry(ko: "SF", en: "sci-fi", category: "장르"),
        TagEntry(ko: "미스터리", en: "mystery", category: "장르"),
        TagEntry(ko: "호러", en: "horror", category: "장르"),
        TagEntry(ko: "스릴러", en: "thriller", category: "장르"),
        TagEntry(ko: "스포츠", en: "sports", category: "장르"),
        TagEntry(ko: "이세계", en: "isekai", category: "장르"),
        TagEntry(ko: "무협", en: "martial arts", category: "장르"),
        TagEntry(ko: "역사", en: "historical", category: "장르"),
        TagEntry(ko: "메카", en: "mecha", category: "장르"),
        TagEntry(ko: "음악", en: "music", category: "장르"),
        TagEntry(ko: "요리", en: "cooking", category: "장르"),
        TagEntry(ko: "치유", en: "healing", category: "장르"),
        TagEntry(ko: "피폐", en: "dark", category: "장르"),
        TagEntry(ko: "백합", en: "yuri", category: "장르"),
        TagEntry(ko: "BL", en: "yaoi", category: "장르"),
        TagEntry(ko: "TS", en: "gender bender", category: "장르"),
        TagEntry(ko: "하렘", en: "harem", category: "장르"),
        TagEntry(ko: "역하렘", en: "reverse harem", category: "장르"),
        TagEntry(ko: "러브코미디", en: "romcom", category: "장르"),

        // 배경 / 상황
        TagEntry(ko: "학원", en: "school", category: "배경"),
        TagEntry(ko: "직장", en: "office", category: "배경"),
        TagEntry(ko: "온천", en: "onsen", category: "배경"),
        TagEntry(ko: "해변", en: "beach", category: "배경"),
        TagEntry(ko: "여름축제", en: "festival", category: "배경"),
        TagEntry(ko: "동거", en: "cohabitation", category: "배경"),
        TagEntry(ko: "신혼", en: "newlywed", category: "배경"),
        TagEntry(ko: "중세", en: "medieval", category: "배경"),
        TagEntry(ko: "사이버펑크", en: "cyberpunk", category: "배경"),
        TagEntry(ko: "아포칼립스", en: "post-apocalyptic", category: "배경"),
        TagEntry(ko: "카페", en: "cafe", category: "배경"),
        TagEntry(ko: "병원", en: "hospital", category: "배경"),

        // 캐릭터 / 의상 / 속성
        TagEntry(ko: "소꿉친구", en: "childhood friend", category: "속성"),
        TagEntry(ko: "선배", en: "senpai", category: "속성"),
        TagEntry(ko: "후배", en: "kouhai", category: "속성"),
        TagEntry(ko: "동급생", en: "classmate", category: "속성"),
        TagEntry(ko: "연상", en: "older woman", category: "속성"),
        TagEntry(ko: "연하", en: "younger", category: "속성"),
        TagEntry(ko: "안경", en: "glasses", category: "속성"),
        TagEntry(ko: "메이드", en: "maid", category: "속성"),
        TagEntry(ko: "간호사", en: "nurse", category: "속성"),
        TagEntry(ko: "무녀", en: "miko", category: "속성"),
        TagEntry(ko: "수녀", en: "nun", category: "속성"),
        TagEntry(ko: "아이돌", en: "idol", category: "속성"),
        TagEntry(ko: "교사", en: "teacher", category: "속성"),
        TagEntry(ko: "오피스레이디", en: "office lady", category: "속성"),
        TagEntry(ko: "기모노", en: "kimono", category: "속성"),
        TagEntry(ko: "유카타", en: "yukata", category: "속성"),
        TagEntry(ko: "바니걸", en: "bunny girl", category: "속성"),
        TagEntry(ko: "치어리더", en: "cheerleader", category: "속성"),
        TagEntry(ko: "수영복", en: "swimsuit", category: "속성"),
        TagEntry(ko: "스타킹", en: "stockings", category: "속성"),
        TagEntry(ko: "가터벨트", en: "garter belt", category: "속성"),
        TagEntry(ko: "코스프레", en: "cosplay", category: "속성"),
        TagEntry(ko: "수인", en: "kemonomimi", category: "속성"),
        TagEntry(ko: "고양이귀", en: "catgirl", category: "속성"),
        TagEntry(ko: "여우귀", en: "fox girl", category: "속성"),
        TagEntry(ko: "엘프", en: "elf", category: "속성"),
        TagEntry(ko: "다크엘프", en: "dark elf", category: "속성"),
        TagEntry(ko: "마족", en: "demon girl", category: "속성"),
        TagEntry(ko: "천사", en: "angel", category: "속성"),
        TagEntry(ko: "흡혈귀", en: "vampire", category: "속성"),
        TagEntry(ko: "마법소녀", en: "magical girl", category: "속성"),
        TagEntry(ko: "갸루", en: "gyaru", category: "속성"),
        TagEntry(ko: "태닝", en: "tanlines", category: "속성"),
        TagEntry(ko: "장발", en: "long hair", category: "속성"),
        TagEntry(ko: "단발", en: "short hair", category: "속성"),
        TagEntry(ko: "트윈테일", en: "twintails", category: "속성"),
        TagEntry(ko: "포니테일", en: "ponytail", category: "속성"),
        TagEntry(ko: "은발", en: "silver hair", category: "속성"),
        TagEntry(ko: "금발", en: "blonde", category: "속성"),
        TagEntry(ko: "흑발", en: "black hair", category: "속성"),
        TagEntry(ko: "츤데레", en: "tsundere", category: "속성"),
        TagEntry(ko: "얀데레", en: "yandere", category: "속성"),
        TagEntry(ko: "쿨데레", en: "kuudere", category: "속성"),
        TagEntry(ko: "보이시", en: "tomboy", category: "속성"),
        TagEntry(ko: "거유", en: "big breasts", category: "속성"),
        TagEntry(ko: "빈유", en: "small breasts", category: "속성"),
        TagEntry(ko: "장신", en: "tall girl", category: "속성"),
        TagEntry(ko: "근육", en: "muscle", category: "속성"),

        // 관계 / 전개
        TagEntry(ko: "단독 커플", en: "sole female / sole male", category: "관계"),
        TagEntry(ko: "부부", en: "married couple", category: "관계"),
        TagEntry(ko: "연인", en: "lovers", category: "관계"),
        TagEntry(ko: "첫사랑", en: "first love", category: "관계"),
        TagEntry(ko: "재회", en: "reunion", category: "관계"),
        TagEntry(ko: "고백", en: "confession", category: "관계"),
        TagEntry(ko: "해피엔딩", en: "happy end", category: "관계"),
        TagEntry(ko: "배드엔딩", en: "bad end", category: "관계"),
        TagEntry(ko: "반전", en: "plot twist", category: "관계"),
    ]

    /// 한/영 태그와 사용자 커스텀 태그를 합쳐 자동완성 후보를 반환한다.
    public static func suggestions(matching query: String, customTags: [String], excluding existing: [String], limit: Int = 12) -> [TagSuggestion] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            .trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        let existingSet = Set(existing.map { $0.lowercased() })
        var results: [TagSuggestion] = []
        var seen: Set<String> = []

        func appendIfNew(_ suggestion: TagSuggestion) {
            let key = suggestion.value.lowercased()
            guard !existingSet.contains(key), !seen.contains(key) else { return }
            seen.insert(key)
            results.append(suggestion)
        }

        // 1. 사용자 커스텀 태그 우선 매칭
        for tag in customTags {
            if q.isEmpty || tag.lowercased().contains(q) {
                appendIfNew(TagSuggestion(value: tag, alias: nil, category: "사용자"))
            }
        }

        // 2. 내장 한/영 태그 매칭 (앞부분 일치 우선)
        let prefixMatches = builtIn.filter { entry in
            q.isEmpty || entry.ko.lowercased().hasPrefix(q) || entry.en.lowercased().hasPrefix(q)
        }
        let containsMatches = builtIn.filter { entry in
            !q.isEmpty && (entry.ko.lowercased().contains(q) || entry.en.lowercased().contains(q))
        }
        for entry in prefixMatches + containsMatches {
            appendIfNew(TagSuggestion(value: entry.ko, alias: entry.en, category: entry.category))
            if results.count >= limit { break }
        }

        return Array(results.prefix(limit))
    }

    /// 검색어가 작품의 태그 목록(한글 값 또는 내장 영문 별칭)과 일치하는지 확인한다.
    public static func workTags(_ tags: [String], matches query: String) -> Bool {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            .trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        guard !q.isEmpty else { return true }
        for tag in tags {
            if tag.lowercased().contains(q) { return true }
            if let entry = builtIn.first(where: { $0.ko.lowercased() == tag.lowercased() }),
               entry.en.lowercased().contains(q) {
                return true
            }
        }
        return false
    }
}
