import CoreGraphics

/// Pure geometry helpers for the region selector.
/// All rects use a top-left origin (SwiftUI view coordinates) unless noted.
enum RegionGeometry {
    enum Corner: CaseIterable {
        case topLeft, topRight, bottomLeft, bottomRight
    }

    /// Minimum side length (in view points) of a selection.
    static let minSize: CGFloat = 30

    /// Frame of an image drawn with `.aspectRatio(contentMode: .fit)` centered in `viewSize`.
    /// Returns `.zero` when either size is degenerate.
    static func renderedImageFrame(imageSize: CGSize, in viewSize: CGSize) -> CGRect {
        guard imageSize.width > 0, imageSize.height > 0,
              viewSize.width > 0, viewSize.height > 0 else { return .zero }
        let imageAspect = imageSize.width / imageSize.height
        let viewAspect = viewSize.width / viewSize.height
        if imageAspect > viewAspect {
            let w = viewSize.width
            let h = w / imageAspect
            return CGRect(x: 0, y: (viewSize.height - h) / 2, width: w, height: h)
        } else {
            let h = viewSize.height
            let w = h * imageAspect
            return CGRect(x: (viewSize.width - w) / 2, y: 0, width: w, height: h)
        }
    }

    /// The largest `aspect` rect scaled by `fill` that fits inside `imageFrame`, centered.
    /// Returns nil when `imageFrame` is empty.
    static func defaultSelection(in imageFrame: CGRect,
                                 aspect: CGFloat = 16.0 / 9.0,
                                 fill: CGFloat = 0.95) -> CGRect? {
        guard imageFrame.width > 0, imageFrame.height > 0, aspect > 0 else { return nil }
        var width = imageFrame.width * fill
        var height = width / aspect
        if height > imageFrame.height * fill {
            height = imageFrame.height * fill
            width = height * aspect
        }
        return CGRect(x: imageFrame.midX - width / 2,
                      y: imageFrame.midY - height / 2,
                      width: width,
                      height: height)
    }

    /// Rect spanned by a drag from `start` to `current`, with both points clamped to `bounds`.
    static func rect(from start: CGPoint, to current: CGPoint, within bounds: CGRect) -> CGRect {
        let a = clamp(start, to: bounds)
        let b = clamp(current, to: bounds)
        return CGRect(x: min(a.x, b.x), y: min(a.y, b.y),
                      width: abs(a.x - b.x), height: abs(a.y - b.y))
    }

    /// `rect` translated so its origin is `origin`, kept fully inside `bounds`.
    static func moved(_ rect: CGRect, to origin: CGPoint, within bounds: CGRect) -> CGRect {
        let x = clamp(origin.x, bounds.minX, bounds.maxX - rect.width)
        let y = clamp(origin.y, bounds.minY, bounds.maxY - rect.height)
        return CGRect(x: x, y: y, width: rect.width, height: rect.height)
    }

    /// `rect` with `corner` dragged to `point`. The opposite corner stays fixed, the result
    /// stays inside `bounds` and never gets smaller than `minSize` on either side.
    static func resized(_ rect: CGRect, corner: Corner, to point: CGPoint,
                        within bounds: CGRect, minSize: CGFloat = minSize) -> CGRect {
        var minX = rect.minX, maxX = rect.maxX
        var minY = rect.minY, maxY = rect.maxY
        switch corner {
        case .topLeft, .bottomLeft:
            minX = clamp(point.x, bounds.minX, maxX - minSize)
        case .topRight, .bottomRight:
            maxX = clamp(point.x, minX + minSize, bounds.maxX)
        }
        switch corner {
        case .topLeft, .topRight:
            minY = clamp(point.y, bounds.minY, maxY - minSize)
        case .bottomLeft, .bottomRight:
            maxY = clamp(point.y, minY + minSize, bounds.maxY)
        }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    /// `rect` expressed as 0–1 fractions of `imageFrame` (top-left origin), after clipping
    /// it to the image. Returns nil when nothing of the image is selected.
    static func normalized(_ rect: CGRect, in imageFrame: CGRect) -> CGRect? {
        guard imageFrame.width > 0, imageFrame.height > 0 else { return nil }
        let clipped = rect.intersection(imageFrame)
        guard !clipped.isNull, clipped.width > 0, clipped.height > 0 else { return nil }
        return CGRect(x: (clipped.minX - imageFrame.minX) / imageFrame.width,
                      y: (clipped.minY - imageFrame.minY) / imageFrame.height,
                      width: clipped.width / imageFrame.width,
                      height: clipped.height / imageFrame.height)
    }

    /// Inverse of `normalized(_:in:)`.
    static func denormalized(_ rect: CGRect, in imageFrame: CGRect) -> CGRect {
        CGRect(x: imageFrame.minX + rect.minX * imageFrame.width,
               y: imageFrame.minY + rect.minY * imageFrame.height,
               width: rect.width * imageFrame.width,
               height: rect.height * imageFrame.height)
    }

    // MARK: - Private

    private static func clamp(_ value: CGFloat, _ lower: CGFloat, _ upper: CGFloat) -> CGFloat {
        max(lower, min(value, upper))
    }

    private static func clamp(_ point: CGPoint, to bounds: CGRect) -> CGPoint {
        CGPoint(x: clamp(point.x, bounds.minX, bounds.maxX),
                y: clamp(point.y, bounds.minY, bounds.maxY))
    }
}
