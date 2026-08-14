import XCTest
@testable import WhiteboardCore

final class StrokeStoreTests: XCTestCase {
    let red: (r: CGFloat, g: CGFloat, b: CGFloat) = (1, 0, 0)

    func testBeginExtendEndCommitsOneStroke() {
        let store = StrokeStore()
        store.begin(at: CGPoint(x: 0, y: 0), color: red, width: 3)
        store.extend(to: CGPoint(x: 10, y: 10))
        store.extend(to: CGPoint(x: 20, y: 5))
        store.end()

        XCTAssertEqual(store.strokes.count, 1)
        XCTAssertEqual(store.strokes[0].points.count, 3)
        XCTAssertNil(store.currentStroke())
    }

    func testUndoRemovesLastStrokeOnly() {
        let store = StrokeStore()
        for i in 0..<3 {
            store.begin(at: CGPoint(x: CGFloat(i), y: 0), color: red, width: 1)
            store.end()
        }
        XCTAssertEqual(store.strokes.count, 3)

        store.undo()
        XCTAssertEqual(store.strokes.count, 2)
        XCTAssertEqual(store.strokes.last?.points.first?.x, 1)
    }

    func testUndoOnEmptyStoreIsNoOp() {
        let store = StrokeStore()
        store.undo()
        XCTAssertEqual(store.strokes.count, 0)
    }

    func testClearDropsCommittedAndInProgressStrokes() {
        let store = StrokeStore()
        store.begin(at: .zero, color: red, width: 1)
        store.end()
        store.begin(at: CGPoint(x: 1, y: 1), color: red, width: 1)

        store.clear()

        XCTAssertEqual(store.strokes.count, 0)
        XCTAssertNil(store.currentStroke())
    }

    func testEndWithoutBeginIsNoOp() {
        let store = StrokeStore()
        store.end()
        XCTAssertEqual(store.strokes.count, 0)
    }

    func testEraserFlagRoundTripsThroughCommit() {
        let store = StrokeStore()
        store.begin(at: .zero, color: red, width: 10, isEraser: true)
        store.end()

        XCTAssertEqual(store.strokes.last?.isEraser, true)
    }

    func testDefaultStrokeIsNotEraser() {
        let store = StrokeStore()
        store.begin(at: .zero, color: red, width: 3)
        store.end()

        XCTAssertEqual(store.strokes.last?.isEraser, false)
    }

    func testDefaultStrokeBrushIsChalk() {
        let store = StrokeStore()
        store.begin(at: .zero, color: red, width: 3)
        store.end()

        XCTAssertEqual(store.strokes.last?.brush, .chalk)
    }

    func testPenBrushRoundTripsThroughCommit() {
        let store = StrokeStore()
        store.begin(at: .zero, color: red, width: 3, brush: .pen)
        store.end()

        XCTAssertEqual(store.strokes.last?.brush, .pen)
    }

    func testEndReturnsCommittedStrokeOnlyOnce() {
        let store = StrokeStore()
        store.begin(at: .zero, color: red, width: 3)
        let committed = store.end()
        let secondCall = store.end()

        XCTAssertNotNil(committed)
        XCTAssertNil(secondCall, "a no-op end() must not re-return the previous stroke")
    }
}
