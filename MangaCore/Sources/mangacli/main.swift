import AppKit
import Foundation
import MangaCore

let usage = """
사용법: mangacli <이미지 또는 폴더>... [--out 폴더] [--model 파일] [--min-score 0.4]
                [--sheet needed|all|page] [--resize 75%|1536px] [--erase] [--language ja|auto]

       mangacli serve [--small]   (시험용: 확장의 네이티브 요청을 표준 입출력으로 처리)

이미지마다 결과 JSON과, 영역을 표시한 PNG를 만든다.
이미지 옆에 <이름>.truth.json이 있으면 정확도도 계산한다.
--sheet: 클라우드 Vision에 보낼 이미지도 만든다. needed = 확인이 필요한 영역만, all = 모든 영역, page = 번호를 붙인 쪽 전체
--resize: 보낼 이미지를 줄인다. 글자가 16px보다 작아지는 압축은 막는다.
--language: 원문 언어. ja = 일본어 고정(기본), auto = 자동 인식
--erase: 원문을 지운 조각과 번역문을 넣을 자리를 <이름>.erase.json으로 만든다.
표시 색: 초록 = 두 OCR이 일치, 주황 = 불일치, 빨강 = 읽지 못함, 파랑 = 말풍선
"""

struct Truth: Decodable { let id, kind, text: String; let box: Box }

struct Score {
    var dialogue = 0, found = 0, confirmed = 0, confirmedRight = 0, disputed = 0, disputedRight = 0, unread = 0, extra = 0
    static func + (a: Score, b: Score) -> Score {
        Score(dialogue: a.dialogue + b.dialogue, found: a.found + b.found, confirmed: a.confirmed + b.confirmed,
              confirmedRight: a.confirmedRight + b.confirmedRight, disputed: a.disputed + b.disputed,
              disputedRight: a.disputedRight + b.disputedRight, unread: a.unread + b.unread, extra: a.extra + b.extra)
    }
    var line: String {
        "대사 \(dialogue) | 검출 \(found) | 일치 \(confirmed)(정답 \(confirmedRight)) | 불일치 \(disputed)(정답 \(disputedRight)) | 못 읽음 \(unread) | 그 외 영역 \(extra)"
    }
}

func evaluate(_ regions: [Region], _ truths: [Truth]) -> (all: Score, byKind: [String: Score]) {
    var byKind: [String: Score] = [:], used = Set<String>()
    for truth in truths where truth.kind != "sfx" {
        var s = Score(dialogue: 1)
        let match = regions.filter { !used.contains($0.id) }.max { $0.textBox.overlap(truth.box) < $1.textBox.overlap(truth.box) }
        if let match, match.textBox.overlap(truth.box) > truth.box.area * 0.5 {
            used.insert(match.id)
            let right = CrossCheck.normalize(match.source) == CrossCheck.normalize(truth.text)
            s.found = 1
            switch match.reading {
            case .confirmed: s.confirmed = 1; s.confirmedRight = right ? 1 : 0
            case .disputed: s.disputed = 1; s.disputedRight = right ? 1 : 0
            case .unread: s.unread = 1
            }
        }
        byKind[truth.kind] = (byKind[truth.kind] ?? Score()) + s
    }
    var all = byKind.values.reduce(Score(), +)
    all.extra = regions.count - used.count
    return (all, byKind)
}

func annotate(_ image: CGImage, _ regions: [Region]) throws -> Data {
    let w = image.width, h = image.height
    let context = try Raster.context(width: w, height: h)
    context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
    NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
    let line = max(2, CGFloat(w) / 400)
    func stroke(_ box: Box, _ color: NSColor, _ width: CGFloat) -> CGRect {
        var r = box.pixels(width: w, height: h)
        r.origin.y = CGFloat(h) - r.maxY
        color.setStroke()
        let path = NSBezierPath(rect: r)
        path.lineWidth = width
        path.stroke()
        return r
    }
    for region in regions {
        if let bubble = region.bubbleBox { _ = stroke(bubble, .systemBlue, line * 0.6) }
        let color: NSColor = switch region.reading { case .confirmed: .systemGreen; case .disputed: .systemOrange; case .unread: .systemRed }
        let r = stroke(region.textBox, color, line)
        NSAttributedString(string: " \(region.order) ", attributes: [
            .font: NSFont.boldSystemFont(ofSize: line * 7), .foregroundColor: NSColor.white, .backgroundColor: color,
        ]).draw(at: CGPoint(x: r.minX, y: r.maxY))
    }
    NSGraphicsContext.current = nil
    guard let result = context.makeImage(), let png = NSBitmapImageRep(cgImage: result).representation(using: .png, properties: [:]) else {
        throw MangaError("표시 이미지를 만들 수 없습니다.")
    }
    return png
}

func images(at path: String) throws -> [URL] {
    let url = URL(fileURLWithPath: path)
    var isFolder: ObjCBool = false
    guard FileManager.default.fileExists(atPath: path, isDirectory: &isFolder) else { throw MangaError("파일이 없습니다: \(path)") }
    guard isFolder.boolValue else { return [url] }
    return try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)
        .filter { ["png", "jpg", "jpeg", "webp", "heic", "avif", "gif"].contains($0.pathExtension.lowercased()) }
        .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
}

func run() async throws {
    var inputs: [String] = [], out = "out", model: String?, minimumScore = 0.4, sheet: String?, sizing = Sheet.Sizing.original, erase = false, language = SourceLanguage.japanese
    var arguments = Array(CommandLine.arguments.dropFirst())
    func value(_ name: String) throws -> String {
        guard !arguments.isEmpty else { throw MangaError("\(name) 뒤에 값이 필요합니다.") }
        return arguments.removeFirst()
    }
    while !arguments.isEmpty {
        let argument = arguments.removeFirst()
        switch argument {
        case "--out": out = try value(argument)
        case "--model": model = try value(argument)
        case "--min-score":
            guard let number = Double(try value(argument)) else { throw MangaError("--min-score는 숫자여야 합니다.") }
            minimumScore = number
        case "--sheet":
            let mode = try value(argument)
            guard ["needed", "all", "page"].contains(mode) else { throw MangaError("--sheet는 needed, all, page 중 하나여야 합니다.") }
            sheet = mode
        case "--resize":
            guard let parsed = Sheet.Sizing(try value(argument)) else { throw MangaError("--resize는 75% 또는 1536px처럼 써야 합니다.") }
            sizing = parsed
        case "--erase": erase = true
        case "--language":
            guard let parsed = SourceLanguage(rawValue: try value(argument)) else { throw MangaError("--language는 ja 또는 auto여야 합니다.") }
            language = parsed
        case "--help", "-h": print(usage); return
        case _ where argument.hasPrefix("--"): throw MangaError("모르는 옵션입니다: \(argument)\n\n\(usage)")
        default: inputs.append(argument)
        }
    }
    guard !inputs.isEmpty else { print(usage); return }

    let reader = PageReader(detector: try TextDetector(modelPath: model ?? bundledModel, minimumScore: minimumScore))
    let folder = URL(fileURLWithPath: out)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]

    var total: Score?, kinds: [String: Score] = [:], failures = 0
    for url in try inputs.flatMap(images) {
        let name = url.deletingPathExtension().lastPathComponent
        do {
            let image = try Raster.load(url)
            let page = try await reader.read(image, keepWeak: sheet != nil, language: language)
            try encoder.encode(page).write(to: folder.appending(path: name + ".json"))
            try annotate(image, page.regions.filter { !$0.weak }).write(to: folder.appending(path: name + ".annotated.png"))
            if let sheet {
                let chosen = page.regions.filter { sheet == "all" || sheet == "page" || $0.needsVision }
                if !chosen.isEmpty {
                    let result = try Sheet.make(image, regions: chosen, wholePage: sheet == "page", sizing: sizing, glyphPixels: page.glyphPixels)
                    try result.jpeg.write(to: folder.appending(path: name + ".sheet.jpg"))
                    try encoder.encode(result.info).write(to: folder.appending(path: name + ".sheet.json"))
                    if result.info.limited { print("  경고: 글자가 너무 작아져 압축을 \(Int(result.info.scale * 100))%에서 멈췄습니다.") }
                }
            }
            if erase {
                let clock = ContinuousClock(), start = clock.now
                let output = try reader.erase(image)
                try encoder.encode(output).write(to: folder.appending(path: name + ".erase.json"))
                print("  지우기 \(clock.now - start)")
            }
            let t = page.milliseconds
            print("\(url.lastPathComponent): 영역 \(page.regions.filter { !$0.weak }.count)개, \(t.total)ms (검출 \(t.detect), OCR \(t.ocr))")
            let truthURL = url.deletingPathExtension().appendingPathExtension("truth.json")
            if let data = try? Data(contentsOf: truthURL) {
                let score = evaluate(page.regions.filter { !$0.weak }, try JSONDecoder().decode([Truth].self, from: data))
                print("  " + score.all.line)
                total = (total ?? Score()) + score.all
                kinds.merge(score.byKind, uniquingKeysWith: +)
            }
        } catch {
            failures += 1
            print("\(url.lastPathComponent): 실패 - \(error.localizedDescription)")
        }
    }
    if let total {
        print("\n합계  " + total.line)
        for (kind, score) in kinds.sorted(by: { $0.key < $1.key }) { print("  \(kind): " + score.line) }
    }
    print("\n결과 폴더: \(folder.path)")
    if failures > 0 { exit(1) }
}

/// 확장 없이 시험할 때 쓴다. 한 줄에 요청 JSON 하나를 받아 답 JSON 한 줄을 쓴다.
func serve() async throws {
    PageService.modelPath = bundledModel
    if CommandLine.arguments.contains("--small") { PageService.smallDevice = true }
    let output = FileHandle.standardOutput, lock = NSLock()
    await withTaskGroup(of: Void.self) { group in
        while let line = readLine() {
            group.addTask {
                let message = (try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any]) ?? [:]
                var reply: [String: Any]
                do {
                    switch message["action"] as? String {
                    case "erase": reply = try PageService.erase(message)
                    case "warm": try await PageService.warm(); reply = ["ok": true]
                    default: reply = try await PageService.read(message)
                    }
                }
                catch { reply = ["error": error.localizedDescription] }
                reply["request"] = message["request"]
                autoreleasepool {
                    let data = (try? JSONSerialization.data(withJSONObject: reply)) ?? Data("{}".utf8)
                    lock.withLock { output.write(data + Data("\n".utf8)) }
                }
            }
        }
    }
}

let bundledModel = URL(fileURLWithPath: #filePath).appending(path: "../../../../vendor/detector/detector-v4-s_int8.onnx").standardized.path

do { if CommandLine.arguments.dropFirst().first == "serve" { try await serve() } else { try await run() } } catch {
    FileHandle.standardError.write(Data("오류: \(error.localizedDescription)\n".utf8))
    exit(1)
}
