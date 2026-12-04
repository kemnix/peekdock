import AppKit
import os.log

private let logger = Logger(subsystem: "dev.kemnix.peekdock", category: "Storage")

/// The outcome of a finished capture session.
struct CaptureSessionResult: Sendable {
    let directory: URL
    let slideCount: Int
}

/// Writes the slides of one capture session to disk.
///
/// Instance methods are not thread-safe: the capture pipeline confines an instance to its serial queue (#6).
/// Static helpers deal with finished sessions on disk and may be called from the main thread.
final class CaptureStorage {
    /// `~/Library/Application Support/PeekDock/sessions` (#17). Created lazily when a session starts.
    static var sessionsRoot: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        return base
            .appendingPathComponent("PeekDock", isDirectory: true)
            .appendingPathComponent("sessions", isDirectory: true)
    }

    private static let slidePrefix = "slide_"

    private let root: URL
    private(set) var sessionDirectory: URL?
    private(set) var slideCount = 0

    /// - Parameter root: where session directories are created. Tests pass a temporary directory.
    init(root: URL = CaptureStorage.sessionsRoot) {
        self.root = root
    }

    /// Creates a new, uniquely named session directory (#4): `yyyy-MM-dd_HH-mm-ss`, with `-2`, `-3`, … on collision.
    func startSession(now: Date = Date()) throws -> URL {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        let baseName = formatter.string(from: now)

        var attempt = 1
        while true {
            let name = attempt == 1 ? baseName : "\(baseName)-\(attempt)"
            let dir = root.appendingPathComponent(name, isDirectory: true)
            do {
                // Without intermediate directories, creation fails if the directory already exists,
                // which makes this an atomic "create if absent".
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
                sessionDirectory = dir
                slideCount = 0
                logger.info("Session started: \(dir.path)")
                return dir
            } catch let error as CocoaError where error.code == .fileWriteFileExists && attempt < 1000 {
                attempt += 1
            }
        }
    }

    func save(image: CGImage) throws -> URL {
        guard let dir = sessionDirectory else {
            throw StorageError.noActiveSession
        }

        let rep = NSBitmapImageRep(cgImage: image)
        guard let pngData = rep.representation(using: .png, properties: [:]) else {
            throw StorageError.encodingFailed
        }

        // 4 digits so lexicographic order (used by the review) matches capture order.
        let fileName = String(format: "\(Self.slidePrefix)%04ld.png", slideCount + 1)
        let fileURL = dir.appendingPathComponent(fileName)
        try pngData.write(to: fileURL, options: .atomic)
        slideCount += 1
        logger.info("Saved: \(fileName)")
        return fileURL
    }

    /// Ends the session. A session without slides has its directory removed.
    @discardableResult
    func endSession() -> CaptureSessionResult? {
        guard let dir = sessionDirectory else { return nil }
        let result = CaptureSessionResult(directory: dir, slideCount: slideCount)
        sessionDirectory = nil
        slideCount = 0
        if result.slideCount == 0 {
            Self.removeSession(at: dir)
        }
        logger.info("Session ended with \(result.slideCount) slides")
        return result
    }

    // MARK: - Finished sessions

    /// Session directories left over from previous runs, newest first.
    static func leftoverSessions(in root: URL = sessionsRoot) -> [URL] {
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }
        return entries
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
    }

    static func slideCount(in directory: URL) -> Int {
        let files = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return files.filter { $0.hasPrefix(slidePrefix) && $0.lowercased().hasSuffix(".png") }.count
    }

    static func removeSession(at url: URL) {
        do {
            try FileManager.default.removeItem(at: url)
            logger.info("Removed session directory: \(url.path)")
        } catch {
            logger.error("Failed to remove session directory: \(String(describing: error))")
        }
    }
}

enum StorageError: LocalizedError {
    case noActiveSession
    case encodingFailed

    var errorDescription: String? {
        switch self {
        case .noActiveSession: localizedErrorDescription("error.noActiveSession")
        case .encodingFailed: localizedErrorDescription("error.encodingFailed")
        }
    }
}
