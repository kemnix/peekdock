import Foundation
import AppKit
import Observation

@Observable
@MainActor
final class ReviewSession {
    private static let lastDestinationKey = "PeekDock.review.lastDestination"

    var slides: [SlideItem] = []
    /// The slide shown in the preview. Tracked by id so it survives reordering.
    var selectedID: SlideItem.ID?
    var exportFormat: ExportFormat = .separatePngs
    var destinationDirectory: URL?

    /// True while an export is running; the UI disables its controls.
    var isExporting = false
    /// Message of the last failed export, shown inline so the user can retry.
    var exportErrorMessage: String?

    @ObservationIgnored let images = ReviewImageCache()

    init() {
        destinationDirectory = Self.initialDestination()
    }

    var selectedSlides: [SlideItem] {
        slides.filter { $0.isSelected }
    }

    var selectedIndex: Int? {
        guard let selectedID else { return nil }
        return slides.firstIndex { $0.id == selectedID }
    }

    var selectedSlide: SlideItem? {
        selectedIndex.map { slides[$0] }
    }

    /// Lists the captured PNGs. Images are not decoded here; thumbnails and the preview are loaded lazily.
    func loadSlides(from directory: URL) throws {
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isRegularFileKey])

        slides = files
            .filter { $0.pathExtension.lowercased() == "png" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
            .map { SlideItem(id: UUID(), originalPath: $0, isSelected: true) }

        selectedID = slides.first?.id
    }

    // MARK: - Ordering

    func moveSlide(from source: IndexSet, to destination: Int) {
        // Selection is id-based, so the previewed slide stays selected after the move.
        slides.move(fromOffsets: source, toOffset: destination)
    }

    // MARK: - Inclusion

    func toggleSelection(id: SlideItem.ID) {
        guard let index = slides.firstIndex(where: { $0.id == id }) else { return }
        slides[index].isSelected.toggle()
    }

    func toggleSelectedSlideInclusion() {
        guard let selectedID else { return }
        toggleSelection(id: selectedID)
    }

    // MARK: - Navigation

    func selectPrevious() {
        guard let index = selectedIndex else {
            selectedID = slides.first?.id
            return
        }
        if index > 0 { selectedID = slides[index - 1].id }
    }

    func selectNext() {
        guard let index = selectedIndex else {
            selectedID = slides.first?.id
            return
        }
        if index < slides.count - 1 { selectedID = slides[index + 1].id }
    }

    // MARK: - Destination

    func setDestination(_ url: URL) {
        destinationDirectory = url
        UserDefaults.standard.set(url.path, forKey: Self.lastDestinationKey)
    }

    private static func initialDestination() -> URL? {
        if let path = UserDefaults.standard.string(forKey: lastDestinationKey) {
            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue {
                return URL(fileURLWithPath: path, isDirectory: true)
            }
        }
        return FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
    }
}

struct SlideItem: Identifiable, Sendable {
    let id: UUID
    /// The captured PNG in the session's temp directory. Export copies/reads this file.
    let originalPath: URL
    var isSelected: Bool
}

enum ExportFormat: Sendable {
    case separatePngs
    case combinedPdf
}
