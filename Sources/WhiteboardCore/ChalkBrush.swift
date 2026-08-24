import CoreGraphics

/// Pure geometry for the chalk brush: resampling a drawn polyline into
/// evenly spaced dab positions, plus per-dab jitter (offset/scale/alpha).
/// Kept AppKit-free like `ColorWheelGeometry`, so it can be unit tested
/// without a window server and reused by both board and overlay rendering.
///
/// Jitter is derived from `(seed, index)` through an integer hash rather than
/// `random()` — deliberately. A stroke redraws every time *any* other stroke
/// on the canvas is committed, undone, or the view resizes. Real randomness
/// would reshuffle every dab on every redraw, and a chalk stroke that visibly
/// shivers reads as broken, not textured.
public enum ChalkBrush {
    /// Spacing between dab centers, in points. Tuned to overlap enough that
    /// individual stamps blend into a continuous stroke rather than reading
    /// as dots.
    public static let dabSpacing: CGFloat = 2.2

    /// Max jitter offset per dab, in points. Zero would make every dab land
    /// exactly on the resampled centerline — the roughness comes from here.
    private static let jitterRadius: CGFloat = 1.6

    /// How much a fast drag lightens the stroke, as a fraction subtracted
    /// from full alpha. 0 disables speed-sensitive alpha entirely.
    private static let speedAlphaFalloff: CGFloat = 0.35

    /// Input-point spacing (i.e. drag speed) at or above which the falloff
    /// above is fully applied.
    private static let speedReferenceDistance: CGFloat = 40

    /// Resamples `points` to roughly `spacing` apart along the polyline's arc
    /// length, so dab density doesn't depend on how fast the mouse moved
    /// while dragging. Returns `points` unchanged for degenerate input
    /// (0-1 points, or a non-positive spacing that would loop forever).
    public static func resample(points: [CGPoint], spacing: CGFloat = dabSpacing) -> [CGPoint] {
        guard points.count > 1, spacing > 0 else { return points }

        var result: [CGPoint] = [points[0]]
        var anchor = points[0]
        var distanceToNext = spacing

        for raw in points.dropFirst() {
            var segmentStart = anchor
            var segmentLength = hypot(raw.x - segmentStart.x, raw.y - segmentStart.y)
            guard segmentLength > 0 else { continue }

            while segmentLength >= distanceToNext {
                let t = distanceToNext / segmentLength
                let dab = CGPoint(x: segmentStart.x + (raw.x - segmentStart.x) * t,
                                   y: segmentStart.y + (raw.y - segmentStart.y) * t)
                result.append(dab)
                segmentStart = dab
                segmentLength = hypot(raw.x - segmentStart.x, raw.y - segmentStart.y)
                distanceToNext = spacing
            }
            distanceToNext -= segmentLength
            anchor = raw
        }
        return result
    }

    /// A stable seed for a whole stroke, derived from its first point so
    /// different strokes get different-looking jitter without needing any
    /// randomness in `StrokeStore` itself.
    public static func seed(for firstPoint: CGPoint) -> Int {
        Int(firstPoint.x * 131 + firstPoint.y * 17)
    }

    /// A stable seed for a text item, derived from its *content* rather than
    /// its anchor point — a text anchor moves during the one-drag reposition
    /// gesture, and re-seeding from a moving point would reshuffle grain on
    /// every `mouseDragged`, the exact shimmer `seed(for:)` above is designed
    /// to avoid for ink.
    public static func seed(for text: String) -> Int {
        var hash = 0
        for scalar in text.unicodeScalars {
            hash = hash &* 31 &+ Int(scalar.value)
        }
        return hash
    }

    /// Deterministic per-speck placement for filling a glyph's interior with
    /// chalk grain: same `(seed, index, size)` always yields the same speck,
    /// so replaying a text item (e.g. after an unrelated undo triggers
    /// `CanvasView.rebuildCache()`) never shimmers.
    public static func speck(seed: Int, index: Int, in size: CGSize) -> (point: CGPoint, radius: CGFloat, alpha: CGFloat) {
        let hx = hash(seed: seed, index: index, salt: 11)
        let hy = hash(seed: seed, index: index, salt: 12)
        let hr = hash(seed: seed, index: index, salt: 13)
        let ha = hash(seed: seed, index: index, salt: 14)
        let point = CGPoint(x: hx * size.width, y: hy * size.height)
        let radius = 0.6 + hr * 1.2
        let alpha = 0.5 + ha * 0.5
        return (point, radius, alpha)
    }

    /// How many specks to scatter across a glyph fill of the given font size
    /// and area. Ramps from none (mush territory) to full density, so small
    /// labels stay legible and large ones read as chalky.
    public static func speckCount(fontSize: CGFloat, area: CGFloat) -> Int {
        guard fontSize >= 14 else { return 0 }
        let ramp = min(max((fontSize - 14) / (28 - 14), 0), 1)
        let density: CGFloat = 0.06 // specks per point² at full ramp
        return Int(area * density * ramp)
    }

    /// Deterministic per-dab jitter: same `(seed, index)` always yields the
    /// same offset/scale/alpha, so undoing a *different* stroke and forcing
    /// a redraw never reshuffles this one.
    public static func dab(seed: Int, index: Int) -> (offset: CGVector, scale: CGFloat, alpha: CGFloat) {
        let h1 = hash(seed: seed, index: index, salt: 1)
        let h2 = hash(seed: seed, index: index, salt: 2)
        let h3 = hash(seed: seed, index: index, salt: 3)
        let h4 = hash(seed: seed, index: index, salt: 4)
        let offset = CGVector(dx: (h1 - 0.5) * 2 * jitterRadius, dy: (h2 - 0.5) * 2 * jitterRadius)
        let scale: CGFloat = 0.7 + h3 * 0.6      // 0.7...1.3
        // Floor raised from 0.55: combined with speedAlpha's own floor
        // (0.65), a wide alpha range let a fast-dragged dab fade to ~36%
        // opacity, reading as haze wherever overlap with neighboring dabs
        // was thin (stroke edges, tips). 0.75 keeps natural variance without
        // ever drawing a dab faint enough to look washed out.
        let alpha: CGFloat = 0.75 + h4 * 0.25    // 0.75...1.0
        return (offset, scale, alpha)
    }

    /// Alpha multiplier from how far apart consecutive *input* points were —
    /// a proxy for drag speed, using data the caller already has. A fast
    /// swipe lightens, matching how chalk actually lays down less pigment
    /// when dragged quickly.
    public static func speedAlpha(pointSpacing: CGFloat) -> CGFloat {
        guard speedAlphaFalloff > 0 else { return 1 }
        let normalized = min(pointSpacing / speedReferenceDistance, 1)
        return 1 - normalized * speedAlphaFalloff
    }

    /// Deterministic float in [0, 1) from three integers. Not cryptographic —
    /// just decorrelated and stable, which is all jitter needs.
    private static func hash(seed: Int, index: Int, salt: Int) -> CGFloat {
        var x = UInt64(bitPattern: Int64(seed)) &* 0x9E3779B97F4A7C15
        x ^= UInt64(bitPattern: Int64(index)) &* 0xBF58476D1CE4E5B9
        x ^= UInt64(bitPattern: Int64(salt)) &* 0x94D049BB133111EB
        x ^= x >> 31
        x = x &* 0x2545F4914F6CDD1D
        x ^= x >> 33
        return CGFloat(x % 1_000_000) / 1_000_000
    }
}
