import AppKit
import ImageIO

/// Decodes slide images off the main thread.
enum ReviewImageLoader {
    /// A downscaled image whose longest edge is at most `maxPixelSize`.
    static func thumbnail(at url: URL, maxPixelSize: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    /// The full-resolution image, decoded eagerly so drawing on the main thread is cheap.
    static func fullImage(at url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [kCGImageSourceShouldCacheImmediately: true]
        return CGImageSourceCreateImageAtIndex(source, 0, options as CFDictionary)
    }
}

/// Caches list thumbnails for a review session. Full-size images are not cached:
/// the preview loads only the slide currently shown.
@MainActor
final class ReviewImageCache {
    /// Thumbnails are drawn at 80×45 pt; 240 px covers Retina with some headroom.
    private static let thumbnailPixelSize = 240

    private let thumbnails = NSCache<NSURL, NSImage>()

    func cachedThumbnail(for url: URL) -> NSImage? {
        thumbnails.object(forKey: url as NSURL)
    }

    func thumbnail(for url: URL) async -> NSImage? {
        if let cached = cachedThumbnail(for: url) { return cached }
        let pixelSize = Self.thumbnailPixelSize
        guard let cgImage = await Task.detached(priority: .userInitiated, operation: {
            ReviewImageLoader.thumbnail(at: url, maxPixelSize: pixelSize)
        }).value else { return nil }
        let image = NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
        thumbnails.setObject(image, forKey: url as NSURL)
        return image
    }

    func fullImage(for url: URL) async -> NSImage? {
        guard let cgImage = await Task.detached(priority: .userInitiated, operation: {
            ReviewImageLoader.fullImage(at: url)
        }).value else { return nil }
        return NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
    }
}
