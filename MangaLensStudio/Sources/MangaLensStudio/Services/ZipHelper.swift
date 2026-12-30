import Foundation

/// ZIP 압축 해제, 이미지 자연 정렬, 번역 완료 후 <원본이름>_<언어>.zip 재압축을 담당한다.
public enum ZipHelper {
    public static let supportedImageExtensions: Set<String> = ["png", "jpg", "jpeg", "webp"]

    public static func isSupportedImage(_ url: URL) -> Bool {
        supportedImageExtensions.contains(url.pathExtension.lowercased())
    }

    public static func isZip(_ url: URL) -> Bool {
        url.pathExtension.lowercased() == "zip"
    }

    /// 원본 ZIP 이름 뒤에 번역 언어를 붙여 출력 ZIP 파일명을 만든다. (예: MyManga.zip -> MyManga_ko.zip)
    public static func outputZipURL(for originalZip: URL, language: TargetLanguage, in outputDirectory: URL) -> URL {
        let stem = originalZip.deletingPathExtension().lastPathComponent
        let baseName = "\(stem)_\(language.code)"
        var candidate = outputDirectory.appendingPathComponent("\(baseName).zip")
        var suffix = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = outputDirectory.appendingPathComponent("\(baseName) (\(suffix)).zip")
            suffix += 1
        }
        return candidate
    }

    /// ZIP 파일을 지정 폴더에 풀고, 내부의 지원 이미지 파일들을 자연 정렬해 반환한다.
    public static func extractImages(from zipURL: URL, to destination: URL) throws -> [URL] {
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        let ditto = Process()
        ditto.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        ditto.arguments = ["-xk", zipURL.path, destination.path]
        let stderr = Pipe()
        ditto.standardError = stderr
        try ditto.run()
        ditto.waitUntilExit()
        if ditto.terminationStatus != 0 {
            let unzip = Process()
            unzip.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
            unzip.arguments = ["-qq", "-o", zipURL.path, "-d", destination.path]
            try unzip.run()
            unzip.waitUntilExit()
            guard unzip.terminationStatus == 0 else {
                let err = String(data: stderr.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
                throw NSError(domain: "ZipHelper", code: Int(unzip.terminationStatus), userInfo: [
                    NSLocalizedDescriptionKey: "ZIP 압축 해제에 실패했습니다: \(zipURL.lastPathComponent) \(err)",
                ])
            }
        }
        return collectSortedImages(in: destination)
    }

    /// 폴더 안의 지원 이미지들을 하위 경로 포함 자연 정렬(1, 2, 10 순서)로 수집한다.
    public static func collectSortedImages(in directory: URL) -> [URL] {
        guard let enumerator = FileManager.default.enumerator(
            at: directory,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }
        var images: [URL] = []
        for case let fileURL as URL in enumerator {
            if fileURL.pathComponents.contains("__MACOSX") { continue }
            guard (try? fileURL.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { continue }
            if isSupportedImage(fileURL) {
                images.append(fileURL)
            }
        }
        return images.sorted { a, b in
            a.path.localizedStandardCompare(b.path) == .orderedAscending
        }
    }

    /// 지정 폴더의 내용을 하나의 ZIP 파일로 묶는다.
    public static func createZip(from directory: URL, to destinationZip: URL) throws {
        try FileManager.default.createDirectory(at: destinationZip.deletingLastPathComponent(), withIntermediateDirectories: true)
        if FileManager.default.fileExists(atPath: destinationZip.path) {
            try FileManager.default.removeItem(at: destinationZip)
        }
        let zip = Process()
        zip.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        zip.currentDirectoryURL = directory
        zip.arguments = ["-qr", "-X", destinationZip.path, "."]
        let stderr = Pipe()
        zip.standardError = stderr
        try zip.run()
        zip.waitUntilExit()
        guard zip.terminationStatus == 0 else {
            let err = String(data: stderr.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            throw NSError(domain: "ZipHelper", code: Int(zip.terminationStatus), userInfo: [
                NSLocalizedDescriptionKey: "ZIP 생성에 실패했습니다: \(err)",
            ])
        }
    }
}
