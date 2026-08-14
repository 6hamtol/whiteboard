import XCTest
@testable import WhiteboardCore

final class ColorWheelGeometryTests: XCTestCase {
    let center = CGPoint(x: 100, y: 100)
    let radius: CGFloat = 50

    func testCenterHasZeroSaturation() {
        let result = ColorWheelGeometry.pick(at: center, center: center, radius: radius)
        XCTAssertEqual(result?.saturation ?? -1, 0, accuracy: 0.0001)
    }

    func testExactEdgeHasFullSaturation() {
        let edge = CGPoint(x: center.x + radius, y: center.y)
        let result = ColorWheelGeometry.pick(at: edge, center: center, radius: radius)
        XCTAssertEqual(result?.saturation ?? -1, 1, accuracy: 0.0001)
    }

    func testOutsideRadiusReturnsNil() {
        let outside = CGPoint(x: center.x + radius + 1, y: center.y)
        XCTAssertNil(ColorWheelGeometry.pick(at: outside, center: center, radius: radius))
    }

    func testHueAtFourCardinalAngles() {
        let east = CGPoint(x: center.x + radius, y: center.y)
        let north = CGPoint(x: center.x, y: center.y + radius)
        let west = CGPoint(x: center.x - radius, y: center.y)
        let south = CGPoint(x: center.x, y: center.y - radius)

        XCTAssertEqual(ColorWheelGeometry.pick(at: east, center: center, radius: radius)?.hue ?? -1, 0, accuracy: 0.0001)
        XCTAssertEqual(ColorWheelGeometry.pick(at: north, center: center, radius: radius)?.hue ?? -1, 0.25, accuracy: 0.0001)
        XCTAssertEqual(ColorWheelGeometry.pick(at: west, center: center, radius: radius)?.hue ?? -1, 0.5, accuracy: 0.0001)
        XCTAssertEqual(ColorWheelGeometry.pick(at: south, center: center, radius: radius)?.hue ?? -1, 0.75, accuracy: 0.0001)
    }

    func testZeroRadiusReturnsNil() {
        XCTAssertNil(ColorWheelGeometry.pick(at: center, center: center, radius: 0))
    }
}
