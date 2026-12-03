import Foundation
import ImageIO
import PDFKit
import UniformTypeIdentifiers
import Vision

extension MyFilePDF {
    /// The text in a picture of a page, read on this Mac by Vision: accurate, with language
    /// correction, in whatever language the page is. nil when it finds none.
    static func recognizeText(_ image: CGImage) -> String? {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.automaticallyDetectsLanguage = true
        do {
            try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        } catch {
            return nil
        }
        let lines = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
        let text = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }
}

/// Pages of PDFs in My files drawn as JPEGs, for the vision model to read a scanned page
/// itself. Kept in a folder of their own under the data root (0700), one file per page and
/// size, named so the same request finds the same file.
enum MyFilePages {
    enum Failure: Error, Equatable {
        case notFound, badPage, unreadable
    }

    static let quality = 0.85

    /// `<fileID>-p<page>-<maxLongSide>.jpg`.
    static func name(fileID: String, page: Int, maxLongSide: Int) -> String {
        "\(fileID)-p\(page)-\(maxLongSide).jpg"
    }

    /// Page `page` (from 1) of `pdf` as a JPEG at most `maxLongSide` pixels on its long side,
    /// in `cache`; drawn once, then reused.
    static func image(pdf: URL, fileID: String, page: Int, maxLongSide: Int, cache: URL) throws -> URL {
        guard UUID(uuidString: fileID) != nil else { throw Failure.notFound }
        let side = min(max(maxLongSide, 64), 4096)
        let url = cache.appendingPathComponent(name(fileID: fileID, page: page, maxLongSide: side))
        if FileManager.default.fileExists(atPath: url.path) { return url }
        guard let document = PDFDocument(url: pdf) else { throw Failure.notFound }
        if document.isLocked, !document.unlock(withPassword: "") { throw Failure.unreadable }
        guard page >= 1, page <= document.pageCount, let pdfPage = document.page(at: page - 1) else { throw Failure.badPage }
        guard let image = MyFilePDF.render(pdfPage, maxLongSide: side) else { throw Failure.unreadable }
        let partial = cache.appendingPathComponent(".\(UUID().uuidString).jpg")
        guard let destination = CGImageDestinationCreateWithURL(partial as CFURL, UTType.jpeg.identifier as CFString, 1, nil)
        else { throw Failure.unreadable }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            try? FileManager.default.removeItem(at: partial)
            throw Failure.unreadable
        }
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: partial.path)
        do {
            try FileManager.default.moveItem(at: partial, to: url)
        } catch {
            try? FileManager.default.removeItem(at: partial)
            // Drawn at the same moment by another caller: theirs is just as good.
            guard FileManager.default.fileExists(atPath: url.path) else { throw Failure.unreadable }
        }
        return url
    }

    /// Deletes every page drawn for a file.
    static func removeCached(fileID: String, in cache: URL) {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: cache.path)) ?? []
        for name in names where name.hasPrefix(fileID + "-") {
            try? FileManager.default.removeItem(at: cache.appendingPathComponent(name))
        }
    }
}

extension MyFiles {
    /// A page of a PDF in My files as a JPEG, at most `maxLongSide` pixels on its long side, for
    /// the vision model to read when a scanned page is cited. Cached; safe off the main thread.
    nonisolated static func pageImage(fileID: String, page: Int, maxLongSide: Int = MyFilePDF.ocrLongSide) throws -> URL {
        let pdf = AppPaths.myFiles.appendingPathComponent(MyFile.fileName(id: fileID, kind: .pdf))
        return try MyFilePages.image(pdf: pdf, fileID: fileID, page: page, maxLongSide: maxLongSide, cache: AppPaths.myFilesPages)
    }
}
