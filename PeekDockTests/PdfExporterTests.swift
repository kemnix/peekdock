import PDFKit
import XCTest
@testable import PeekDock

final class PdfExporterTests: XCTestCase {
    private var sourceDir: URL!
    private var destination: URL!
    private var slides: [SlideItem] = []

    override func setUpWithError() throws {
        sourceDir = try TestImages.makeTempDirectory()
        destination = try TestImages.makeTempDirectory()
        // Three small PNGs with different sizes and contents.
        let specs: [(CGSize, CGFloat)] = [
            (CGSize(width: 320, height: 180), 0.0),
            (CGSize(width: 400, height: 300), 0.4),
            (CGSize(width: 160, height: 90), 0.8),
        ]
        slides = try specs.enumerated().map { index, spec in
            let url = sourceDir.appendingPathComponent(String(format: "slide_%04d.png", index + 1))
            let image = TestImages.bars([CGRect(x: 10, y: 10, width: 50 + 20 * index, height: 20)],
                                        color: CGColor(gray: spec.1, alpha: 1), size: spec.0)
            try TestImages.writePNG(image, to: url)
            return SlideItem(id: UUID(), originalPath: url, isSelected: true)
        }
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: sourceDir)
        try? FileManager.default.removeItem(at: destination)
    }

    private func contents(_ dir: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted()
    }

    /// The export base name is `slides_<timestamp>` with second resolution. To make collisions deterministic,
    /// pre-create items for the current and the next few seconds.
    private func occupyExportNames(pathExtension: String?) throws -> Set<String> {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        let now = Date()
        var names = Set<String>()
        for offset in 0..<5 {
            let base = "slides_" + formatter.string(from: now.addingTimeInterval(TimeInterval(offset)))
            names.insert(base)
            if let pathExtension {
                let url = destination.appendingPathComponent(base + "." + pathExtension)
                XCTAssertTrue(FileManager.default.createFile(atPath: url.path, contents: Data("existing".utf8)))
            } else {
                try FileManager.default.createDirectory(at: destination.appendingPathComponent(base),
                                                        withIntermediateDirectories: false)
            }
        }
        return names
    }

    // MARK: pdfPageSize

    func testPdfPageSize() {
        XCTAssertEqual(PdfExporter.pdfPageSize(forPixelWidth: 1920, height: 1080), CGSize(width: 960, height: 540))
        XCTAssertEqual(PdfExporter.pdfPageSize(forPixelWidth: 1000, height: 750), CGSize(width: 960, height: 720))
        XCTAssertEqual(PdfExporter.pdfPageSize(forPixelWidth: 480, height: 960), CGSize(width: 960, height: 1920))
        // 960 * 3 / 7 = 411.43 → rounded.
        XCTAssertEqual(PdfExporter.pdfPageSize(forPixelWidth: 7, height: 3), CGSize(width: 960, height: 411))
    }

    // MARK: Separate PNGs

    func testPngExportCopiesOnlySelectedSlidesInOrder() throws {
        slides[1].isSelected = false
        let folder = try PdfExporter.export(slides: slides, format: .separatePngs, destination: destination)

        XCTAssertEqual(folder.deletingLastPathComponent().standardizedFileURL, destination.standardizedFileURL)
        XCTAssertTrue(folder.lastPathComponent.hasPrefix("slides_"))
        XCTAssertEqual(try contents(folder), ["slide_001.png", "slide_002.png"])
        // Copied byte-for-byte (no re-encoding).
        XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent("slide_001.png")),
                       try Data(contentsOf: slides[0].originalPath))
        XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent("slide_002.png")),
                       try Data(contentsOf: slides[2].originalPath))
    }

    func testPngExportRespectsGivenOrder() throws {
        let reordered = [slides[2], slides[0]]
        let folder = try PdfExporter.export(slides: reordered, format: .separatePngs, destination: destination)
        XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent("slide_001.png")),
                       try Data(contentsOf: slides[2].originalPath))
        XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent("slide_002.png")),
                       try Data(contentsOf: slides[0].originalPath))
    }

    func testPngExportCreatesDestinationIfMissing() throws {
        let nested = destination.appendingPathComponent("a/b", isDirectory: true)
        let folder = try PdfExporter.export(slides: slides, format: .separatePngs, destination: nested)
        XCTAssertEqual(try contents(folder).count, 3)
    }

    func testPngExportNeverOverwritesExistingFolder() throws {
        let occupied = try occupyExportNames(pathExtension: nil)
        let first = try PdfExporter.export(slides: slides, format: .separatePngs, destination: destination)
        let firstName = first.lastPathComponent
        XCTAssertTrue(firstName.hasSuffix(" (2)"), firstName)
        XCTAssertTrue(occupied.contains(String(firstName.dropLast(4))), firstName)

        let second = try PdfExporter.export(slides: slides, format: .separatePngs, destination: destination)
        XCTAssertNotEqual(first, second)
        XCTAssertTrue(second.lastPathComponent.hasSuffix(" (2)") || second.lastPathComponent.hasSuffix(" (3)"),
                      second.lastPathComponent)
        // Pre-existing folders are left untouched (still empty).
        for name in occupied {
            XCTAssertEqual(try contents(destination.appendingPathComponent(name)), [])
        }
    }

    func testPngExportRemovesPartialFolderOnFailure() throws {
        let missing = SlideItem(id: UUID(), originalPath: sourceDir.appendingPathComponent("missing.png"), isSelected: true)
        XCTAssertThrowsError(try PdfExporter.export(slides: [slides[0], missing], format: .separatePngs,
                                                    destination: destination))
        XCTAssertEqual(try contents(destination), [])
    }

    // MARK: Combined PDF

    func testPdfExportContainsOnlySelectedSlides() throws {
        slides[1].isSelected = false
        let url = try PdfExporter.export(slides: slides, format: .combinedPdf, destination: destination)

        XCTAssertEqual(url.pathExtension, "pdf")
        XCTAssertTrue(url.lastPathComponent.hasPrefix("slides_"))
        let document = try XCTUnwrap(PDFDocument(url: url))
        XCTAssertEqual(document.pageCount, 2)
        // Page sizes follow each slide's aspect ratio at 960 pt width (320×180 and 160×90 → 960×540).
        for index in 0..<2 {
            let bounds = try XCTUnwrap(document.page(at: index)).bounds(for: .mediaBox)
            XCTAssertEqual(bounds.size, CGSize(width: 960, height: 540))
        }
    }

    func testPdfPageSizesMatchSlides() throws {
        let url = try PdfExporter.export(slides: slides, format: .combinedPdf, destination: destination)
        let document = try XCTUnwrap(PDFDocument(url: url))
        XCTAssertEqual(document.pageCount, 3)
        XCTAssertEqual(document.page(at: 1)?.bounds(for: .mediaBox).size, CGSize(width: 960, height: 720))
    }

    func testPdfExportNeverOverwritesExistingFile() throws {
        let occupied = try occupyExportNames(pathExtension: "pdf")
        let first = try PdfExporter.export(slides: slides, format: .combinedPdf, destination: destination)
        let firstBase = first.deletingPathExtension().lastPathComponent
        XCTAssertTrue(firstBase.hasSuffix(" (2)"), firstBase)
        XCTAssertTrue(occupied.contains(String(firstBase.dropLast(4))), firstBase)
        XCTAssertEqual(PDFDocument(url: first)?.pageCount, 3)

        let second = try PdfExporter.export(slides: slides, format: .combinedPdf, destination: destination)
        XCTAssertNotEqual(first, second)
        XCTAssertEqual(PDFDocument(url: second)?.pageCount, 3)
        for name in occupied {
            XCTAssertEqual(try Data(contentsOf: destination.appendingPathComponent(name + ".pdf")), Data("existing".utf8))
        }
    }

    func testRepeatedExportsGetUniqueNames() throws {
        // Without pre-created items: three exports in a row (usually within the same second) never collide.
        let urls = try (0..<3).map { _ in
            try PdfExporter.export(slides: slides, format: .combinedPdf, destination: destination)
        }
        XCTAssertEqual(Set(urls).count, 3)
        XCTAssertEqual(try contents(destination).count, 3)
    }

    func testPdfExportWithUnreadableImageThrowsAndLeavesNothing() throws {
        let bogus = sourceDir.appendingPathComponent("bogus.png")
        try Data("not a png".utf8).write(to: bogus)
        let item = SlideItem(id: UUID(), originalPath: bogus, isSelected: true)
        XCTAssertThrowsError(try PdfExporter.export(slides: [slides[0], item], format: .combinedPdf,
                                                    destination: destination)) { error in
            guard case ExportError.imageLoadFailed(let name) = error else {
                return XCTFail("Unexpected error: \(error)")
            }
            XCTAssertEqual(name, "bogus.png")
        }
        XCTAssertEqual(try contents(destination), [])
    }

    // MARK: Errors

    func testNoSelectedSlidesThrows() {
        let none = slides.map { SlideItem(id: $0.id, originalPath: $0.originalPath, isSelected: false) }
        for format in [ExportFormat.separatePngs, .combinedPdf] {
            XCTAssertThrowsError(try PdfExporter.export(slides: none, format: format, destination: destination)) { error in
                guard case ExportError.noSlidesSelected = error else {
                    return XCTFail("Unexpected error: \(error)")
                }
            }
        }
        XCTAssertThrowsError(try PdfExporter.export(slides: [], format: .combinedPdf, destination: destination))
    }
}
