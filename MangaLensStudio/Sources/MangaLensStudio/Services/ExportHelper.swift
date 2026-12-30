import CoreGraphics
import Foundation
import MangaCore

/// 번역된 페이지 폴더를 ZIP, CBZ, PDF 또는 폴더로 내보낸다.
public enum ExportHelper {
    public static func outputURL(title: String, language: TargetLanguage, format: ExportFormat, in outputDirectory: URL) -> URL {
        let sanitized = title.replacingOccurrences(of: #"[/\\:?%*"|<>]"#, with: "_", options: .regularExpression)
        let baseName = "\(sanitized)_\(language.code)"
        let ext = format.fileExtension
        func makeCandidate(_ name: String) -> URL {
            ext.isEmpty
                ? outputDirectory.appendingPathComponent(name, isDirectory: true)
                : outputDirectory.appendingPathComponent("\(name).\(ext)")
        }
        var candidate = makeCandidate(baseName)
        var suffix = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = makeCandidate("\(baseName) (\(suffix))")
            suffix += 1
        }
        return candidate
    }

    /// 번역 이미지 폴더를 지정된 형식으로 내보내고 생성된 경로를 반환한다.
    public static func export(translatedDirectory: URL, title: String, language: TargetLanguage, format: ExportFormat, to outputDirectory: URL) throws -> URL {
        try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
        let dest = outputURL(title: title, language: language, format: format, in: outputDirectory)
        switch format {
        case .zip, .cbz:
            try ZipHelper.createZip(from: translatedDirectory, to: dest)
        case .pdf:
            let images = ZipHelper.collectSortedImages(in: translatedDirectory)
            try createPDF(from: images, to: dest)
        case .folder:
            try FileManager.default.copyItem(at: translatedDirectory, to: dest)
        }
        return dest
    }

    /// 이미지 목록을 순서대로 하나의 PDF 파일로 합친다.
    public static func createPDF(from imageURLs: [URL], to destinationPDF: URL) throws {
        guard !imageURLs.isEmpty else {
            throw MangaError("PDF로 만들 이미지가 없습니다.")
        }
        try FileManager.default.createDirectory(at: destinationPDF.deletingLastPathComponent(), withIntermediateDirectories: true)
        if FileManager.default.fileExists(atPath: destinationPDF.path) {
            try FileManager.default.removeItem(at: destinationPDF)
        }
        guard let consumer = CGDataConsumer(url: destinationPDF as CFURL),
              let pdfContext = CGContext(consumer: consumer, mediaBox: nil, nil) else {
            throw MangaError("PDF 파일을 생성할 수 없습니다.")
        }
        for url in imageURLs {
            try autoreleasepool {
                let image = try Raster.load(url)
                var mediaBox = CGRect(x: 0, y: 0, width: image.width, height: image.height)
                pdfContext.beginPage(mediaBox: &mediaBox)
                pdfContext.draw(image, in: mediaBox)
                pdfContext.endPage()
            }
        }
        pdfContext.closePDF()
    }
}
