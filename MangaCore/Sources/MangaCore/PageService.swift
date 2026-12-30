import CoreGraphics
import CoreText
import Foundation
import VisionKit

/// 확장의 요청(JSON)을 받아 쪽을 읽거나 지운다.
/// iOS는 메모리 한도 보호를 위해 항상 코어 1개만 쓰며, macOS는 경량 모드 OFF 시 코어 2개로 병렬 처리한다.
public enum PageService {
    nonisolated(unsafe) public static var modelPath = Bundle.main.path(forResource: "detector-v4-s_int8", ofType: "onnx")
    /// 메모리가 적은 기기인지. 첫 요청 전에만 바꿀 수 있다.
    #if os(iOS)
    nonisolated(unsafe) public static var smallDevice = true
    private static let maxCores = 1
    #else
    nonisolated(unsafe) public static var smallDevice = ProcessInfo.processInfo.physicalMemory <= 8 << 30
    private static let maxCores = 2
    #endif

    private static let poolLock = NSLock()
    nonisolated(unsafe) private static var readers: [Int: PageReader] = [:]

    /// iOS는 항상 0번 코어 1개 + 저메모리 모드로 동작한다.
    /// macOS는 light == true면 1코어, light == false면 key 해시로 0/1번 코어를 나눠 2코어 병렬 처리한다.
    /// 같은 쪽의 read와 erase는 같은 key를 받으므로 항상 같은 코어의 검출 캐시를 공유한다.
    private static func reader(forKey key: Int, light: Bool) throws -> PageReader {
        let slot = (!light && maxCores > 1) ? abs(key) % maxCores : 0
        if let existing = poolLock.withLock({ readers[slot] }) {
            return existing
        }
        guard let modelPath else { throw MangaError("검출 모델 파일이 없습니다.") }
        #if os(iOS)
        let threads = 2
        let lowMemory = true
        #else
        let cpu = ProcessInfo.processInfo.activeProcessorCount
        let threads = light ? (smallDevice ? 2 : 4) : max(2, min(4, cpu / 2))
        let lowMemory = smallDevice && light
        #endif
        let created = PageReader(detector: try TextDetector(modelPath: modelPath, threads: threads, lowMemory: lowMemory))
        return poolLock.withLock {
            if let existing = readers[slot] { return existing }
            readers[slot] = created
            return created
        }
    }

    /// image(base64), light(메모리를 덜 쓰는 처리), language("ja"|"auto"), sheet("none"|"needed"|"all"), wholePage, resize("original"|"75%"|"1536px")
    public static func read(_ message: [String: Any]) async throws -> [String: Any] {
        defer { giveBack() }
        let light = isLight(message)
        let k = key(message)
        let image = try autoreleasepool { try image(message) }
        let language = SourceLanguage(rawValue: message["language"] as? String ?? "") ?? .japanese
        let page = try await reader(forKey: k, light: light).read(image, keepWeak: true, language: language, light: light, key: k)
        var reply = try json(page)
        let mode = message["sheet"] as? String ?? "needed"
        let chosen = mode == "none" ? [] : page.regions.filter { mode == "all" || $0.needsVision }
        if !chosen.isEmpty {
            let sizing = Sheet.Sizing(message["resize"] as? String ?? "") ?? .original
            let sheet = try Sheet.make(image, regions: chosen, wholePage: message["wholePage"] as? Bool ?? false, sizing: sizing, glyphPixels: page.glyphPixels)
            reply["sheet"] = ["mime": "image/jpeg", "base64": sheet.jpeg.base64EncodedString(), "numbers": chosen.map(\.order), "limited": sheet.info.limited]
        }
        reply["busy"] = isBusy
        reply["memory"] = Memory.report()
        return reply
    }

    /// 검출 모델과 OCR을 미리 불러온다. 처음 부를 때만 몇 초 걸릴 수 있다.
    public static func warm() async throws {
        let context = try Raster.context(width: 300, height: 300)
        let font = CTFontCreateUIFontForLanguage(.system, 40, "ja" as CFString)!
        let text = CFAttributedStringCreate(nil, "これはテスト" as CFString, [kCTFontAttributeName: font] as CFDictionary)!
        context.textPosition = CGPoint(x: 30, y: 140)
        CTLineDraw(CTLineCreateWithAttributedString(text), context)
        guard let image = context.makeImage() else { return }
        async let page = reader(forKey: 0, light: smallDevice).read(image)
        async let lines = AppleOCR.analyze(image, with: ImageAnalyzer())
        _ = try await (page, lines)
    }

    public static func erase(_ message: [String: Any]) throws -> [String: Any] {
        defer { giveBack() }
        let light = isLight(message)
        let k = key(message)
        return try autoreleasepool {
            let image = try image(message)
            return ["width": image.width, "height": image.height,
                    "regions": try reader(forKey: k, light: light).erase(image, light: light, key: k).map(json)]
        }
    }

    /// 다 쓴 메모리를 시스템에 바로 돌려준다. 그대로 두면 쪽마다 쌓여 iPhone에서 종료될 수 있다.
    private static func giveBack() { if smallDevice { malloc_zone_pressure_relief(nil, 0) } }

    private static func key(_ message: [String: Any]) -> Int {
        var hasher = Hasher()
        hasher.combine(message["image"] as? String)
        hasher.combine(isLight(message))
        return hasher.finalize()
    }

    private static func isLight(_ message: [String: Any]) -> Bool { message["light"] as? Bool ?? false }

    /// 저전력 모드이거나 기기가 뜨거우면 미리 처리하는 양을 줄여야 한다.
    private static var isBusy: Bool {
        let info = ProcessInfo.processInfo
        return info.isLowPowerModeEnabled || info.thermalState == .serious || info.thermalState == .critical
    }

    private static func image(_ message: [String: Any]) throws -> CGImage {
        guard let text = message["image"] as? String, let data = Data(base64Encoded: text) else { throw MangaError("이미지가 없습니다.") }
        #if os(iOS)
        let limit: Int? = isLight(message) ? 6_000_000 : 10_000_000
        #else
        let limit: Int? = isLight(message) ? 6_000_000 : nil
        #endif
        return try Raster.load(data, maxPixels: limit)
    }

    private static func json(_ value: some Encodable) throws -> [String: Any] {
        try JSONSerialization.jsonObject(with: JSONEncoder().encode(value)) as? [String: Any] ?? [:]
    }
}
