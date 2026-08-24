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
    /// Non-nil marks this a text item instead of ink: `points[0]` is the
    /// text's baseline anchor (left edge, on the baseline) and `width` is
    /// its font point size (not a stroke width). Lives in the same ordered
    /// array as ink so eraser ordering, undo, clear, and cache replay need
    /// no separate path — see `CanvasView.drawStroke`'s dispatch.
    public var text: String?

    public init(points: [CGPoint], color: (r: CGFloat, g: CGFloat, b: CGFloat), width: CGFloat, isEraser: Bool = false, brush: Brush = .chalk, text: String? = nil) {
        self.points = points
        self.color = color
        self.width = width
        self.isEraser = isEraser
        self.brush = brush
        self.text = text
    }

    /// A one-point "stroke" carrying a text label: `anchor` is the baseline
    /// left point. The sanctioned way to build a text item — keeps
    /// `points.count == 1` and `isEraser == false` invariants in one place
    /// instead of leaving every call site to get them right by hand.
    public static func text(_ string: String, at anchor: CGPoint, size: CGFloat,
                             color: (r: CGFloat, g: CGFloat, b: CGFloat), brush: Brush) -> Stroke {
        Stroke(points: [anchor], color: color, width: size, isEraser: false, brush: brush, text: string)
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

    /// Appends an already-built item straight to `strokes` — for text, which
    /// has no drag to accumulate via `begin`/`extend`/`end`.
    public func commit(_ stroke: Stroke) {
        strokes.append(stroke)
    }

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
