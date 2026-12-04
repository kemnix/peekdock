import Foundation
import CoreGraphics
import ImageIO
import os.log

private let logger = Logger(subsystem: "dev.kemnix.peekdock", category: "PdfExporter")

/// Writes the reviewed slides to disk. All entry points are synchronous, touch no UI or
/// main-actor state, and are safe to call from a background task.
enum PdfExporter {
    /// Page width used for PDF export. 960 × 540 pt is the standard 16:9 presentation slide size;
    /// pages keep the slide's aspect ratio and embed the image at its full pixel resolution.
    static let pdfPageWidth: CGFloat = 960

    /// Exports `slides` (only those with `isSelected`, in the given order) into `destination`.
    /// - Returns: The created folder (`.separatePngs`) or PDF file (`.combinedPdf`).
    ///   Existing items are never overwritten; a " (2)", " (3)", … suffix is added instead.
    @discardableResult
    static func export(slides: [SlideItem], format: ExportFormat, destination: URL) throws -> URL {
        let selectedSlides = slides.filter { $0.isSelected }
        guard !selectedSlides.isEmpty else {
            throw ExportError.noSlidesSelected
        }

        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)

        let baseName = "slides_\(timestamp())"
        switch format {
        case .separatePngs:
            return try exportSeparatePngs(slides: selectedSlides, destination: destination, baseName: baseName)
        case .combinedPdf:
            return try exportCombinedPdf(slides: selectedSlides, destination: destination, baseName: baseName)
        }
    }

    // MARK: - PNG

    /// Copies the captured PNG files as-is (no re-encoding) into a new, uniquely named folder.
    private static func exportSeparatePngs(slides: [SlideItem], destination: URL, baseName: String) throws -> URL {
        let fileManager = FileManager.default
        let folderURL = try createUniqueDirectory(in: destination, baseName: baseName)

        do {
            for (index, slide) in slides.enumerated() {
                let fileName = String(format: "slide_%03ld.png", index + 1)
                try fileManager.copyItem(at: slide.originalPath, to: folderURL.appendingPathComponent(fileName))
            }
        } catch {
            // Don't leave a half-written folder behind; the user can retry from the review window.
            try? fileManager.removeItem(at: folderURL)
            throw error
        }

        logger.info("Exported \(slides.count) PNGs to \(folderURL.path)")
        return folderURL
    }

    private static func createUniqueDirectory(in parent: URL, baseName: String) throws -> URL {
        var attempt = 1
        while true {
            let url = parent.appendingPathComponent(uniqueName(baseName, attempt: attempt), isDirectory: true)
            do {
                // Without intermediate directories this fails if the item already exists,
                // so the existence check and creation are a single step.
                try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
                return url
            } catch CocoaError.fileWriteFileExists {
                attempt += 1
            }
        }
    }

    // MARK: - PDF

    private static func exportCombinedPdf(slides: [SlideItem], destination: URL, baseName: String) throws -> URL {
        let fileManager = FileManager.default
        let tempURL = fileManager.temporaryDirectory
            .appendingPathComponent("PeekDock-export-\(UUID().uuidString).pdf")
        defer { try? fileManager.removeItem(at: tempURL) }

        try writePdf(slides: slides, to: tempURL)

        var attempt = 1
        while true {
            let target = destination.appendingPathComponent(uniqueName(baseName, attempt: attempt) + ".pdf")
            do {
                // moveItem refuses to overwrite, which gives us collision-safe naming.
                try fileManager.moveItem(at: tempURL, to: target)
                logger.info("Exported combined PDF: \(target.path)")
                return target
            } catch CocoaError.fileWriteFileExists {
                attempt += 1
            }
        }
    }

    private static func writePdf(slides: [SlideItem], to url: URL) throws {
        guard let context = CGContext(url as CFURL, mediaBox: nil, nil) else {
            throw ExportError.pdfCreationFailed
        }

        for slide in slides {
            try autoreleasepool {
                guard let source = CGImageSourceCreateWithURL(slide.originalPath as CFURL, nil),
                      let image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCache: false] as CFDictionary),
                      image.width > 0, image.height > 0 else {
                    context.closePDF()
                    throw ExportError.imageLoadFailed(slide.originalPath.lastPathComponent)
                }

                let pageSize = pdfPageSize(forPixelWidth: image.width, height: image.height)
                var mediaBox = CGRect(origin: .zero, size: pageSize)
                let pageInfo = [kCGPDFContextMediaBox as String: Data(bytes: &mediaBox, count: MemoryLayout<CGRect>.size)]
                context.beginPDFPage(pageInfo as CFDictionary)
                context.interpolationQuality = .high
                context.draw(image, in: mediaBox)
                context.endPDFPage()
            }
        }

        context.closePDF()

        guard FileManager.default.fileExists(atPath: url.path) else {
            throw ExportError.pdfCreationFailed
        }
    }

    /// Scales the page so it is `pdfPageWidth` points wide while keeping the aspect ratio.
    /// The image itself is embedded at full pixel resolution.
    static func pdfPageSize(forPixelWidth width: Int, height: Int) -> CGSize {
        let scale = pdfPageWidth / CGFloat(width)
        return CGSize(width: pdfPageWidth, height: (CGFloat(height) * scale).rounded())
    }

    // MARK: - Naming

    private static func uniqueName(_ baseName: String, attempt: Int) -> String {
        attempt == 1 ? baseName : "\(baseName) (\(attempt))"
    }

    private static func timestamp() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        return formatter.string(from: Date())
    }
}

enum ExportError: LocalizedError {
    case noSlidesSelected
    case pdfCreationFailed
    case imageLoadFailed(String)

    /// Resolved without touching `LocalizationManager` (main-actor isolated), because export
    /// errors are created and often described on a background task.
    var errorDescription: String? {
        switch self {
        case .noSlidesSelected:
            return ExportLocalization.t("error.noSlidesSelected")
        case .pdfCreationFailed:
            return ExportLocalization.t("error.pdfCreationFailed")
        case .imageLoadFailed(let fileName):
            return String(format: ExportLocalization.t("export.error.imageLoadFailed"), fileName)
        }
    }
}

/// Thread-safe localized string lookup mirroring `LocalizationManager`'s language choice
/// (UserDefaults key "PeekDock.language", falling back to the system's preferred language).
enum ExportLocalization {
    private static let languageKey = "PeekDock.language"

    static func t(_ key: String) -> String {
        NSLocalizedString(key, bundle: bundle(), value: key, comment: "")
    }

    private static func bundle() -> Bundle {
        let language: String
        if let stored = UserDefaults.standard.string(forKey: languageKey) {
            language = stored
        } else {
            language = (Locale.preferredLanguages.first ?? "en").hasPrefix("ja") ? "ja" : "en"
        }
        guard let path = Bundle.main.path(forResource: language, ofType: "lproj"),
              let bundle = Bundle(path: path) else {
            return .main
        }
        return bundle
    }
}
