import ScreenCaptureKit
import CoreImage
import AppKit
import CoreGraphics
import os.log

private let logger = Logger(subsystem: "dev.kemnix.peekdock", category: "ScreenCapture")

/// Finds the Zoom window, takes the region-selection snapshot and creates capture sessions for the
/// window chosen at snapshot time (#10).
@MainActor
final class ScreenCaptureManager {
    private let appState: AppState

    /// The window shown in the last snapshot; the region the user selects refers to this window.
    private var snapshotWindowID: CGWindowID?

    init(appState: AppState) {
        self.appState = appState
    }

    func checkPermission() {
        appState.hasScreenCapturePermission = CGPreflightScreenCaptureAccess()
    }

    /// Takes a single snapshot of the Zoom meeting window for region selection and remembers that window.
    func takeZoomSnapshot() async throws -> NSImage {
        snapshotWindowID = nil
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)

        guard let zoomWindow = ZoomWindowMatcher.bestCaptureWindow(in: content) else {
            throw CaptureError.zoomWindowNotFound
        }

        let config = CaptureSession.makeConfiguration(for: zoomWindow)
        logger.info("Snapshot target: '\(zoomWindow.title ?? "Untitled")' \(Int(zoomWindow.frame.width))x\(Int(zoomWindow.frame.height)) -> \(config.width)x\(config.height)")

        let cgImage = try await SCScreenshotManager.captureImage(
            contentFilter: SCContentFilter(desktopIndependentWindow: zoomWindow),
            configuration: config
        )
        snapshotWindowID = zoomWindow.windowID
        return NSImage(cgImage: cgImage, size: zoomWindow.frame.size)
    }

    /// Creates a session that captures the window from the last snapshot. Call `start()` on it.
    func makeSession(
        cropRegion: CGRect?,
        onSlideSaved: @escaping @Sendable (Int, CGImage) -> Void,
        onStreamStopped: @escaping @Sendable (Error) -> Void,
        onWindowClosed: @escaping @MainActor () -> Void
    ) throws -> CaptureSession {
        guard let windowID = snapshotWindowID else { throw CaptureError.zoomWindowNotFound }
        return CaptureSession(
            windowID: windowID,
            cropRegion: cropRegion,
            onSlideSaved: onSlideSaved,
            onStreamStopped: onStreamStopped,
            onWindowClosed: onWindowClosed
        )
    }
}

/// One run of the capture stream. Control methods run on the main actor; frames are handled on the
/// pipeline's serial queue. Each session has its own stream output, so callbacks from an old stream can
/// never reach a newer session (#6).
@MainActor
final class CaptureSession {
    private let windowID: CGWindowID
    private let pipeline: CapturePipeline
    private let output: StreamOutput
    private let onWindowClosed: @MainActor () -> Void

    private var stream: SCStream?
    private var isStreamRunning = false
    private var stopRequested = false
    private var capturedSize: CGSize = .zero
    private var startTask: Task<URL, Error>?
    private var stopTask: Task<CaptureSessionResult?, Never>?
    private var resizeTask: Task<Void, Never>?

    /// Polling interval for window resizes (#14).
    private static let resizeCheckInterval: Duration = .seconds(1)

    init(
        windowID: CGWindowID,
        cropRegion: CGRect?,
        onSlideSaved: @escaping @Sendable (Int, CGImage) -> Void,
        onStreamStopped: @escaping @Sendable (Error) -> Void,
        onWindowClosed: @escaping @MainActor () -> Void
    ) {
        self.windowID = windowID
        self.onWindowClosed = onWindowClosed
        let pipeline = CapturePipeline(onSlideSaved: onSlideSaved)
        self.pipeline = pipeline
        self.output = StreamOutput(pipeline: pipeline, cropRegion: cropRegion, onStop: onStreamStopped)
    }

    /// Starts the stream. Returns the session directory. Safe to race with `stop()`.
    func start() async throws -> URL {
        if let startTask { return try await startTask.value }
        let task = Task { try await self.performStart() }
        startTask = task
        return try await task.value
    }

    /// Stops the stream, waits for pending saves and ends the session. Idempotent; waits for an in-flight start.
    func stop() async -> CaptureSessionResult? {
        if let stopTask { return await stopTask.value }
        let task = Task { await self.performStop() }
        stopTask = task
        return await task.value
    }

    private func performStart() async throws -> URL {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        try checkNotStopped()

        guard let window = content.windows.first(where: { $0.windowID == windowID }) else {
            throw CaptureError.zoomWindowNotFound
        }

        let directory = try await pipeline.start()
        try checkNotStopped()

        let config = Self.makeConfiguration(for: window)
        capturedSize = window.frame.size
        logger.info("Capturing '\(window.title ?? "untitled")' \(Int(window.frame.width))x\(Int(window.frame.height)) -> \(config.width)x\(config.height)")

        let newStream = SCStream(
            filter: SCContentFilter(desktopIndependentWindow: window),
            configuration: config,
            delegate: output
        )
        try newStream.addStreamOutput(output, type: .screen, sampleHandlerQueue: pipeline.queue)
        stream = newStream
        try await newStream.startCapture()
        isStreamRunning = true
        try checkNotStopped()

        resizeTask = Task { [weak self] in await self?.monitorWindowSize() }
        logger.info("Screen capture started")
        return directory
    }

    private func checkNotStopped() throws {
        if stopRequested { throw CancellationError() }
    }

    private func performStop() async -> CaptureSessionResult? {
        stopRequested = true
        resizeTask?.cancel()
        resizeTask = nil

        // Let an in-flight start settle so its stream can't outlive this session.
        _ = await startTask?.result

        if let stream, isStreamRunning {
            do {
                try await stream.stopCapture()
            } catch {
                // Already stopped (e.g. after didStopWithError).
                logger.info("stopCapture: \(String(describing: error))")
            }
        }
        isStreamRunning = false
        stream = nil

        let result = await pipeline.finish()
        logger.info("Screen capture stopped (\(result?.slideCount ?? 0) slides)")
        return result
    }

    /// Keeps the stream's output size equal to the window size (× backing scale), so the content always fills
    /// the frame and the normalized crop stays aligned after the Zoom window is resized (#14).
    /// Also notices when the captured window no longer exists (the meeting was left) and reports it through
    /// `onWindowClosed`, instead of relying only on ScreenCaptureKit stopping the stream.
    private func monitorWindowSize() async {
        // A single "gone" can be a transient glitch in the window list (e.g. while Zoom recreates its window);
        // only two consecutive polls without the window end the capture. Local, so every capture starts at 0.
        var consecutiveGone = 0
        while !Task.isCancelled {
            try? await Task.sleep(for: Self.resizeCheckInterval)
            guard !Task.isCancelled, isStreamRunning, let stream else { continue }

            // Include off-screen windows: a minimised window or one on another Space still exists.
            let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
            guard !Task.isCancelled, isStreamRunning else { continue }

            switch Self.windowPresence(of: windowID, in: content?.windows.map(\.windowID)) {
            case .unknown:
                consecutiveGone = 0
                continue
            case .gone:
                consecutiveGone += 1
                guard consecutiveGone >= 2 else {
                    logger.debug("Captured window \(self.windowID) missing from the window list; checking again")
                    continue
                }
                logger.info("Captured window \(self.windowID) no longer exists; stopping capture")
                onWindowClosed()
                return
            case .present:
                consecutiveGone = 0
            }

            guard let window = content?.windows.first(where: { $0.windowID == windowID }),
                  window.frame.size != capturedSize else { continue }

            capturedSize = window.frame.size
            let config = Self.makeConfiguration(for: window)
            do {
                try await stream.updateConfiguration(config)
                logger.info("Window resized; stream now \(config.width)x\(config.height)")
            } catch {
                logger.error("Failed to update stream configuration: \(String(describing: error))")
            }
        }
    }

    enum WindowPresence: Equatable {
        case present
        case gone
        /// The window list could not be fetched; never treated as closed.
        case unknown
    }

    /// Whether `windowID` is among `windowIDs` (the IDs of all windows, on- and off-screen).
    /// `nil` means the list could not be fetched; an empty list is implausible (there is always some window)
    /// and is treated as unknown too, so a glitch never ends a capture.
    nonisolated static func windowPresence(of windowID: CGWindowID, in windowIDs: [CGWindowID]?) -> WindowPresence {
        guard let windowIDs, !windowIDs.isEmpty else { return .unknown }
        return windowIDs.contains(windowID) ? .present : .gone
    }

    /// Stream / screenshot configuration at the display's backing scale (#7).
    static func makeConfiguration(for window: SCWindow) -> SCStreamConfiguration {
        let scale = scaleFactor(for: window)
        let config = SCStreamConfiguration()
        config.width = max(1, Int((window.frame.width * scale).rounded()))
        config.height = max(1, Int((window.frame.height * scale).rounded()))
        config.minimumFrameInterval = CMTime(value: 1, timescale: 2) // at most 2 fps
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.showsCursor = false
        // Until the resize monitor catches up, scale the window into the frame without distortion.
        // StreamOutput uses the frame's content rect, so letterboxing doesn't shift the crop.
        config.scalesToFit = true
        config.preservesAspectRatio = true
        return config
    }

    private static func scaleFactor(for window: SCWindow) -> CGFloat {
        // SCWindow.frame uses top-left-origin global coordinates; NSScreen uses bottom-left.
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        let winFrame = window.frame
        let flipped = CGRect(
            x: winFrame.origin.x,
            y: primaryHeight - winFrame.origin.y - winFrame.height,
            width: winFrame.width,
            height: winFrame.height
        )
        let screen = NSScreen.screens.max { a, b in
            a.frame.intersection(flipped).area < b.frame.intersection(flipped).area
        }
        let best = (screen.map { $0.frame.intersects(flipped) } ?? false) ? screen : NSScreen.main
        return best?.backingScaleFactor ?? 2.0
    }
}

private extension CGRect {
    var area: CGFloat { isNull ? 0 : width * height }
}

/// SCStream output + delegate for one stream. Immutable; frames arrive on the pipeline queue.
private final class StreamOutput: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    private let pipeline: CapturePipeline
    /// Normalized (0–1, top-left origin) crop relative to the window content. nil = whole window.
    private let cropRegion: CGRect?
    private let onStop: @Sendable (Error) -> Void
    private let ciContext = CIContext()

    init(pipeline: CapturePipeline, cropRegion: CGRect?, onStop: @escaping @Sendable (Error) -> Void) {
        self.pipeline = pipeline
        self.cropRegion = cropRegion
        self.onStop = onStop
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sampleBuffer.isValid,
              let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let info = attachments.first,
              let rawStatus = info[.status] as? Int,
              SCFrameStatus(rawValue: rawStatus) == .complete,  // #13: idle/blank/suspended frames carry no new content
              let imageBuffer = sampleBuffer.imageBuffer else { return }

        // Convert to a CGImage copy right away; the pixel buffer must not outlive this callback.
        let ciImage = CIImage(cvImageBuffer: imageBuffer)
        let extent = ciImage.extent
        let content = contentRect(in: extent, info: info)

        var cropTopLeft = content
        if let region = cropRegion {
            cropTopLeft = CGRect(
                x: content.minX + region.minX * content.width,
                y: content.minY + region.minY * content.height,
                width: region.width * content.width,
                height: region.height * content.height
            )
        }
        // Core Image uses a bottom-left origin.
        let cropRect = CGRect(
            x: cropTopLeft.minX,
            y: extent.height - cropTopLeft.maxY,
            width: cropTopLeft.width,
            height: cropTopLeft.height
        ).integral.intersection(extent)

        guard !cropRect.isEmpty, let cgImage = ciContext.createCGImage(ciImage, from: cropRect) else { return }
        pipeline.handleFrame(cgImage)
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        logger.error("Stream stopped with error: \(String(describing: error))")
        onStop(error)
    }

    /// Where the window content lies in the frame, in pixels (top-left origin). The content rect is reported
    /// in points; it differs from the full frame when the window was resized and the stream letterboxes it.
    private func contentRect(in extent: CGRect, info: [SCStreamFrameInfo: Any]) -> CGRect {
        guard let dict = info[.contentRect] as? NSDictionary,
              let rect = CGRect(dictionaryRepresentation: dict as CFDictionary),
              rect.width > 0, rect.height > 0 else { return extent }
        let scale = (info[.scaleFactor] as? NSNumber).map { CGFloat($0.doubleValue) } ?? 1
        let tolerance: CGFloat = 2
        let bounds = extent.insetBy(dx: -tolerance, dy: -tolerance)

        let scaled = CGRect(x: rect.minX * scale, y: rect.minY * scale, width: rect.width * scale, height: rect.height * scale)
        if bounds.contains(scaled) { return scaled.intersection(extent) }
        if bounds.contains(rect) { return rect.intersection(extent) }
        return extent
    }
}

enum CaptureError: LocalizedError {
    case zoomWindowNotFound

    var errorDescription: String? {
        switch self {
        case .zoomWindowNotFound: localizedErrorDescription("error.zoomWindowNotFound")
        }
    }
}
