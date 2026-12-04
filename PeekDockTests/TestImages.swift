import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Synthetic slide images for tests.
enum TestImages {
    static let defaultSize = CGSize(width: 512, height: 288)

    /// Draws into a fresh RGBA context (white background) and returns the image.
    static func make(size: CGSize = defaultSize,
                     background: CGColor = CGColor(gray: 1, alpha: 1),
                     _ draw: (CGContext) -> Void = { _ in }) -> CGImage {
        let context = CGContext(
            data: nil,
            width: Int(size.width),
            height: Int(size.height),
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        context.setFillColor(background)
        context.fill(CGRect(origin: .zero, size: size))
        draw(context)
        return context.makeImage()!
    }

    /// Filled rectangles in a solid color (text lines, bullets, pictures).
    static func bars(_ rects: [CGRect],
                     color: CGColor = CGColor(gray: 0, alpha: 1),
                     size: CGSize = defaultSize,
                     background: CGColor = CGColor(gray: 1, alpha: 1)) -> CGImage {
        make(size: size, background: background) { ctx in
            ctx.setFillColor(color)
            ctx.fill(rects)
        }
    }

    /// `from` with `to` drawn over it at `fraction` opacity, like a cross-fade frame.
    static func blend(_ from: CGImage, _ to: CGImage, fraction: CGFloat) -> CGImage {
        let size = CGSize(width: from.width, height: from.height)
        return make(size: size) { ctx in
            let rect = CGRect(origin: .zero, size: size)
            ctx.draw(from, in: rect)
            ctx.setAlpha(fraction)
            ctx.draw(to, in: rect)
        }
    }

    /// Writes `image` as a PNG file.
    static func writePNG(_ image: CGImage, to url: URL) throws {
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { throw CocoaError(.fileWriteUnknown) }
    }

    /// A fresh temporary directory, removed by the caller's teardown.
    static func makeTempDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("PeekDockTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}
