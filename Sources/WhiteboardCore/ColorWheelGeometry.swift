import CoreGraphics

/// Maps a click point inside a circular color wheel to (hue, saturation).
/// Kept as a pure function so the wheel's rendering and its hit-testing use the
/// exact same math by construction — the bitmap is painted pixel-by-pixel with
/// this same formula, so there's no risk of the displayed color at a point
/// disagreeing with the color picked when you click that point.
public enum ColorWheelGeometry {
    /// Returns nil if `point` falls outside the wheel's circle.
    /// hue and saturation are both in 0...1.
    public static func pick(at point: CGPoint, center: CGPoint, radius: CGFloat) -> (hue: CGFloat, saturation: CGFloat)? {
        guard radius > 0 else { return nil }
        let dx = point.x - center.x
        let dy = point.y - center.y
        let distance = (dx * dx + dy * dy).squareRoot()
        guard distance <= radius else { return nil }

        let saturation = min(distance / radius, 1)
        var angle = atan2(dy, dx) // -π...π, 0 = east, counterclockwise positive
        if angle < 0 { angle += 2 * .pi }
        let hue = angle / (2 * .pi)
        return (hue, saturation)
    }
}
