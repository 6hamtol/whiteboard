import XCTest
@testable import WhiteboardCore

final class ChalkBrushTests: XCTestCase {
    func testResampleProducesEvenlySpacedPoints() {
        let points = [CGPoint(x: 0, y: 0), CGPoint(x: 10, y: 0)]
        let result = ChalkBrush.resample(points: points, spacing: 2)

        XCTAssertEqual(result.map(\.x), [0, 2, 4, 6, 8, 10])
        XCTAssertTrue(result.allSatisfy { $0.y == 0 })
    }

    func testResampleSinglePointReturnsUnchanged() {
        let points = [CGPoint(x: 3, y: 4)]
        XCTAssertEqual(ChalkBrush.resample(points: points, spacing: 2), points)
    }

    func testResampleNonPositiveSpacingReturnsInputUnchanged() {
        let points = [CGPoint(x: 0, y: 0), CGPoint(x: 5, y: 5), CGPoint(x: 9, y: 1)]
        XCTAssertEqual(ChalkBrush.resample(points: points, spacing: 0), points)
    }

    /// The load-bearing test: jitter must never depend on wall-clock
    /// randomness. If this ever starts failing, a stroke will visibly
    /// shiver every time an unrelated stroke elsewhere triggers a redraw.
    func testDabIsDeterministicForSameSeedAndIndex() {
        let first = ChalkBrush.dab(seed: 42, index: 7)
        let second = ChalkBrush.dab(seed: 42, index: 7)

        XCTAssertEqual(first.offset.dx, second.offset.dx)
        XCTAssertEqual(first.offset.dy, second.offset.dy)
        XCTAssertEqual(first.scale, second.scale)
        XCTAssertEqual(first.alpha, second.alpha)
    }

    func testDabVariesAcrossIndices() {
        let a = ChalkBrush.dab(seed: 42, index: 0)
        let b = ChalkBrush.dab(seed: 42, index: 1)

        XCTAssertFalse(a.offset.dx == b.offset.dx && a.offset.dy == b.offset.dy)
    }

    func testDabScaleAndAlphaStayInExpectedRange() {
        for index in 0..<50 {
            let d = ChalkBrush.dab(seed: 1, index: index)
            XCTAssertGreaterThanOrEqual(d.scale, 0.7)
            XCTAssertLessThanOrEqual(d.scale, 1.3)
            XCTAssertGreaterThanOrEqual(d.alpha, 0.55)
            XCTAssertLessThanOrEqual(d.alpha, 1.0)
        }
    }

    func testSpeedAlphaIsFullAtZeroSpacingAndLightensWithSpeed() {
        XCTAssertEqual(ChalkBrush.speedAlpha(pointSpacing: 0), 1)
        XCTAssertLessThan(ChalkBrush.speedAlpha(pointSpacing: 1000), 1)
        XCTAssertGreaterThan(ChalkBrush.speedAlpha(pointSpacing: 10), ChalkBrush.speedAlpha(pointSpacing: 30))
    }

    // MARK: - Text seed & speck (chalk-textured glyphs)

    func testTextSeedIsStableAndContentDependent() {
        XCTAssertEqual(ChalkBrush.seed(for: "안녕"), ChalkBrush.seed(for: "안녕"))
        XCTAssertNotEqual(ChalkBrush.seed(for: "안녕"), ChalkBrush.seed(for: "안녕하세요"))
    }

    /// The load-bearing test for text grain: if this fails, a label will
    /// visibly shimmer every time an unrelated stroke elsewhere triggers
    /// `CanvasView.rebuildCache()`.
    func testSpeckIsDeterministicForSameSeedAndIndex() {
        let size = CGSize(width: 100, height: 30)
        let first = ChalkBrush.speck(seed: 99, index: 3, in: size)
        let second = ChalkBrush.speck(seed: 99, index: 3, in: size)

        XCTAssertEqual(first.point, second.point)
        XCTAssertEqual(first.radius, second.radius)
        XCTAssertEqual(first.alpha, second.alpha)
    }

    func testSpeckVariesAcrossIndices() {
        let size = CGSize(width: 100, height: 30)
        let a = ChalkBrush.speck(seed: 99, index: 0, in: size)
        let b = ChalkBrush.speck(seed: 99, index: 1, in: size)

        XCTAssertFalse(a.point == b.point)
    }

    func testSpecksStayWithinBounds() {
        let size = CGSize(width: 80, height: 24)
        for index in 0..<50 {
            let speck = ChalkBrush.speck(seed: 7, index: index, in: size)
            XCTAssertGreaterThanOrEqual(speck.point.x, 0)
            XCTAssertLessThanOrEqual(speck.point.x, size.width)
            XCTAssertGreaterThanOrEqual(speck.point.y, 0)
            XCTAssertLessThanOrEqual(speck.point.y, size.height)
        }
    }

    func testSpeckCountIsZeroBelowLegibilityFloor() {
        XCTAssertEqual(ChalkBrush.speckCount(fontSize: 12, area: 5000), 0)
    }

    func testSpeckCountGrowsWithFontSize() {
        let small = ChalkBrush.speckCount(fontSize: 16, area: 5000)
        let large = ChalkBrush.speckCount(fontSize: 32, area: 5000)
        XCTAssertLessThan(small, large)
    }
}
