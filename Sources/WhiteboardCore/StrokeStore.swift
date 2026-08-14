import CoreGraphics

/// Which renderer draws a stroke's ink. Orthogonal to `isEraser` — an eraser
/// stroke stays a clean `.clear` punch regardless of brush, so "erase" never
/// leaves a chalky residue.
public enum Brush: Equatable {
    case chalk
    case pen
}

/// One pen or eraser stroke: the points the user dragged through, plus the
/// color/width it was drawn with at the time. An eraser stroke is just a
/// stroke rendered with a "clear" compositing mode instead of a color, so it
/// replays through the same undo/redraw path as ink with no special-casing.
public struct Stroke {
    public var points: [CGPoint]
    public var color: (r: CGFloat, g: CGFloat, b: CGFloat)
    public var width: CGFloat
    public var isEraser: Bool
    public var brush: Brush

    public init(points: [CGPoint], color: (r: CGFloat, g: CGFloat, b: CGFloat), width: CGFloat, isEraser: Bool = false, brush: Brush = .chalk) {
        self.points = points
        self.color = color
        self.width = width
        self.isEraser = isEraser
        self.brush = brush
    }
}

/// Holds committed strokes plus the one currently being drawn. AppKit-free so
/// it can be unit tested without a window server.
public final class StrokeStore {
    public private(set) var strokes: [Stroke] = []
    private var current: Stroke?

    public init() {}

    public func begin(at point: CGPoint, color: (r: CGFloat, g: CGFloat, b: CGFloat), width: CGFloat, isEraser: Bool = false, brush: Brush = .chalk) {
        current = Stroke(points: [point], color: color, width: width, isEraser: isEraser, brush: brush)
    }

    public func extend(to point: CGPoint) {
        current?.points.append(point)
    }

    /// Commits the in-progress stroke and returns it (or `nil` if there was
    /// none) — callers that cache committed strokes incrementally need to
    /// know exactly what got added, since `strokes.last` after a no-op
    /// `end()` would silently point at a stroke committed earlier.
    @discardableResult
    public func end() -> Stroke? {
        guard let stroke = current, stroke.points.count > 0 else { return nil }
        strokes.append(stroke)
        current = nil
        return stroke
    }

    public func currentStroke() -> Stroke? { current }

    public func undo() {
        if !strokes.isEmpty {
            strokes.removeLast()
        }
    }

    public func clear() {
        strokes.removeAll()
        current = nil
    }
}
