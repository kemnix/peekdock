import CoreGraphics
import XCTest
@testable import PeekDock

final class RegionGeometryTests: XCTestCase {
    private let accuracy: CGFloat = 1e-9

    private func assertEqual(_ a: CGRect?, _ b: CGRect, file: StaticString = #filePath, line: UInt = #line) {
        guard let a else { return XCTFail("rect is nil", file: file, line: line) }
        XCTAssertEqual(a.origin.x, b.origin.x, accuracy: accuracy, "x", file: file, line: line)
        XCTAssertEqual(a.origin.y, b.origin.y, accuracy: accuracy, "y", file: file, line: line)
        XCTAssertEqual(a.width, b.width, accuracy: accuracy, "width", file: file, line: line)
        XCTAssertEqual(a.height, b.height, accuracy: accuracy, "height", file: file, line: line)
    }

    private func assertInside(_ inner: CGRect, _ outer: CGRect, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertGreaterThanOrEqual(inner.minX, outer.minX - accuracy, file: file, line: line)
        XCTAssertGreaterThanOrEqual(inner.minY, outer.minY - accuracy, file: file, line: line)
        XCTAssertLessThanOrEqual(inner.maxX, outer.maxX + accuracy, file: file, line: line)
        XCTAssertLessThanOrEqual(inner.maxY, outer.maxY + accuracy, file: file, line: line)
    }

    // MARK: renderedImageFrame

    func testRenderedImageFrameWideImageIsLetterboxed() {
        let frame = RegionGeometry.renderedImageFrame(imageSize: CGSize(width: 1600, height: 900),
                                                      in: CGSize(width: 800, height: 800))
        assertEqual(frame, CGRect(x: 0, y: 175, width: 800, height: 450))
    }

    func testRenderedImageFrameTallImageIsPillarboxed() {
        let frame = RegionGeometry.renderedImageFrame(imageSize: CGSize(width: 900, height: 1600),
                                                      in: CGSize(width: 800, height: 800))
        assertEqual(frame, CGRect(x: 175, y: 0, width: 450, height: 800))
    }

    func testRenderedImageFrameSameAspectFillsView() {
        let frame = RegionGeometry.renderedImageFrame(imageSize: CGSize(width: 1920, height: 1080),
                                                      in: CGSize(width: 640, height: 360))
        assertEqual(frame, CGRect(x: 0, y: 0, width: 640, height: 360))
    }

    func testRenderedImageFrameDegenerateSizesReturnZero() {
        XCTAssertEqual(RegionGeometry.renderedImageFrame(imageSize: .zero, in: CGSize(width: 100, height: 100)), .zero)
        XCTAssertEqual(RegionGeometry.renderedImageFrame(imageSize: CGSize(width: 100, height: 0),
                                                         in: CGSize(width: 100, height: 100)), .zero)
        XCTAssertEqual(RegionGeometry.renderedImageFrame(imageSize: CGSize(width: 100, height: 100), in: .zero), .zero)
    }

    // MARK: defaultSelection

    func testDefaultSelectionIsCentered16by9() throws {
        let frame = CGRect(x: 10, y: 20, width: 1600, height: 900)
        let selection = try XCTUnwrap(RegionGeometry.defaultSelection(in: frame))
        XCTAssertEqual(selection.width / selection.height, 16.0 / 9.0, accuracy: 1e-9)
        XCTAssertEqual(selection.width, 1600 * 0.95, accuracy: accuracy)
        XCTAssertEqual(selection.midX, frame.midX, accuracy: accuracy)
        XCTAssertEqual(selection.midY, frame.midY, accuracy: accuracy)
        assertInside(selection, frame)
    }

    func testDefaultSelectionStaysInsideVeryWideFrame() throws {
        let frame = CGRect(x: 0, y: 50, width: 3000, height: 40)
        let selection = try XCTUnwrap(RegionGeometry.defaultSelection(in: frame))
        assertInside(selection, frame)
        XCTAssertEqual(selection.height, 40 * 0.95, accuracy: accuracy)
        XCTAssertEqual(selection.width / selection.height, 16.0 / 9.0, accuracy: 1e-9)
    }

    func testDefaultSelectionStaysInsideVeryTallFrame() throws {
        let frame = CGRect(x: 30, y: 0, width: 40, height: 3000)
        let selection = try XCTUnwrap(RegionGeometry.defaultSelection(in: frame))
        assertInside(selection, frame)
        XCTAssertEqual(selection.width, 40 * 0.95, accuracy: accuracy)
        XCTAssertEqual(selection.width / selection.height, 16.0 / 9.0, accuracy: 1e-9)
    }

    func testDefaultSelectionNilForEmptyFrameOrBadAspect() {
        XCTAssertNil(RegionGeometry.defaultSelection(in: .zero))
        XCTAssertNil(RegionGeometry.defaultSelection(in: CGRect(x: 0, y: 0, width: 100, height: 0)))
        XCTAssertNil(RegionGeometry.defaultSelection(in: CGRect(x: 0, y: 0, width: 100, height: 100), aspect: 0))
    }

    // MARK: rect(from:to:within:)

    func testRectFromDragNormalizesDirection() {
        let bounds = CGRect(x: 0, y: 0, width: 200, height: 200)
        let rect = RegionGeometry.rect(from: CGPoint(x: 150, y: 120), to: CGPoint(x: 50, y: 20), within: bounds)
        assertEqual(rect, CGRect(x: 50, y: 20, width: 100, height: 100))
    }

    func testRectFromDragClampsBothPoints() {
        let bounds = CGRect(x: 10, y: 10, width: 100, height: 100)
        let rect = RegionGeometry.rect(from: CGPoint(x: 50, y: 50), to: CGPoint(x: 500, y: -20), within: bounds)
        assertEqual(rect, CGRect(x: 50, y: 10, width: 60, height: 40))

        let outside = RegionGeometry.rect(from: CGPoint(x: -100, y: -100), to: CGPoint(x: 999, y: 999), within: bounds)
        assertEqual(outside, bounds)
    }

    // MARK: moved

    func testMovedClampsInsideBounds() {
        let bounds = CGRect(x: 0, y: 0, width: 100, height: 100)
        let rect = CGRect(x: 10, y: 10, width: 40, height: 30)
        assertEqual(RegionGeometry.moved(rect, to: CGPoint(x: 20, y: 25), within: bounds),
                    CGRect(x: 20, y: 25, width: 40, height: 30))
        assertEqual(RegionGeometry.moved(rect, to: CGPoint(x: 100, y: 100), within: bounds),
                    CGRect(x: 60, y: 70, width: 40, height: 30))
        assertEqual(RegionGeometry.moved(rect, to: CGPoint(x: -50, y: -5), within: bounds),
                    CGRect(x: 0, y: 0, width: 40, height: 30))
    }

    // MARK: resized

    func testResizedKeepsOppositeCornerFixed() {
        let bounds = CGRect(x: 0, y: 0, width: 200, height: 200)
        let rect = CGRect(x: 50, y: 50, width: 100, height: 100)
        assertEqual(RegionGeometry.resized(rect, corner: .topLeft, to: CGPoint(x: 20, y: 30), within: bounds),
                    CGRect(x: 20, y: 30, width: 130, height: 120))
        assertEqual(RegionGeometry.resized(rect, corner: .bottomRight, to: CGPoint(x: 180, y: 170), within: bounds),
                    CGRect(x: 50, y: 50, width: 130, height: 120))
        assertEqual(RegionGeometry.resized(rect, corner: .topRight, to: CGPoint(x: 160, y: 40), within: bounds),
                    CGRect(x: 50, y: 40, width: 110, height: 110))
        assertEqual(RegionGeometry.resized(rect, corner: .bottomLeft, to: CGPoint(x: 40, y: 160), within: bounds),
                    CGRect(x: 40, y: 50, width: 110, height: 110))
    }

    func testResizedClampsToBounds() {
        let bounds = CGRect(x: 0, y: 0, width: 200, height: 200)
        let rect = CGRect(x: 50, y: 50, width: 100, height: 100)
        assertEqual(RegionGeometry.resized(rect, corner: .topLeft, to: CGPoint(x: -100, y: -100), within: bounds),
                    CGRect(x: 0, y: 0, width: 150, height: 150))
        assertEqual(RegionGeometry.resized(rect, corner: .bottomRight, to: CGPoint(x: 999, y: 999), within: bounds),
                    CGRect(x: 50, y: 50, width: 150, height: 150))
    }

    func testResizedEnforcesMinSize() {
        let bounds = CGRect(x: 0, y: 0, width: 200, height: 200)
        let rect = CGRect(x: 50, y: 50, width: 100, height: 100)
        // Dragging past the opposite corner stops at minSize.
        assertEqual(RegionGeometry.resized(rect, corner: .topLeft, to: CGPoint(x: 190, y: 190), within: bounds),
                    CGRect(x: 120, y: 120, width: 30, height: 30))
        assertEqual(RegionGeometry.resized(rect, corner: .bottomRight, to: CGPoint(x: 0, y: 0), within: bounds),
                    CGRect(x: 50, y: 50, width: 30, height: 30))
        assertEqual(RegionGeometry.resized(rect, corner: .topRight, to: CGPoint(x: 0, y: 199), within: bounds, minSize: 10),
                    CGRect(x: 50, y: 140, width: 10, height: 10))
        XCTAssertEqual(RegionGeometry.minSize, 30)
    }

    // MARK: normalized / denormalized

    func testNormalizedRoundTrip() throws {
        let imageFrame = CGRect(x: 100, y: 50, width: 400, height: 200)
        let rect = CGRect(x: 150, y: 100, width: 200, height: 50)
        let normalized = try XCTUnwrap(RegionGeometry.normalized(rect, in: imageFrame))
        assertEqual(normalized, CGRect(x: 0.125, y: 0.25, width: 0.5, height: 0.25))
        assertEqual(RegionGeometry.denormalized(normalized, in: imageFrame), rect)
    }

    func testNormalizedFullImageIsUnitRect() {
        let imageFrame = CGRect(x: 12, y: 34, width: 640, height: 360)
        assertEqual(RegionGeometry.normalized(imageFrame, in: imageFrame), CGRect(x: 0, y: 0, width: 1, height: 1))
    }

    func testNormalizedClipsToImage() {
        let imageFrame = CGRect(x: 100, y: 50, width: 400, height: 200)
        // Extends past the top-left of the image.
        let rect = CGRect(x: 50, y: 0, width: 100, height: 100)
        assertEqual(RegionGeometry.normalized(rect, in: imageFrame), CGRect(x: 0, y: 0, width: 0.125, height: 0.25))
        // Larger than the image on all sides.
        assertEqual(RegionGeometry.normalized(CGRect(x: 0, y: 0, width: 1000, height: 1000), in: imageFrame),
                    CGRect(x: 0, y: 0, width: 1, height: 1))
    }

    func testNormalizedNilCases() {
        let imageFrame = CGRect(x: 100, y: 50, width: 400, height: 200)
        // Entirely outside.
        XCTAssertNil(RegionGeometry.normalized(CGRect(x: 0, y: 0, width: 50, height: 40), in: imageFrame))
        // Only touching the edge (zero-area intersection).
        XCTAssertNil(RegionGeometry.normalized(CGRect(x: 500, y: 50, width: 50, height: 50), in: imageFrame))
        // Empty selection inside the image.
        XCTAssertNil(RegionGeometry.normalized(CGRect(x: 200, y: 100, width: 0, height: 50), in: imageFrame))
        // Degenerate image frame.
        XCTAssertNil(RegionGeometry.normalized(CGRect(x: 0, y: 0, width: 10, height: 10), in: .zero))
    }
}
