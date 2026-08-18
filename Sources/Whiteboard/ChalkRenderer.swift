import AppKit
import WhiteboardCore

/// Renders a `.chalk` `Stroke` as a series of jittered, textured dabs instead
/// of one smooth bezier stroke — a plain stroked path can't look like chalk
/// no matter the color, since the edge stays mathematically clean. Eraser
/// strokes never come through here; `CanvasView` keeps those on the old
/// clean `.clear`-composite bezier path regardless of brush, so "erase"
/// never leaves a chalky residue behind.
enum ChalkRenderer {
    /// Per-(color, width) stamp cache. A stamp encodes only the particle
    /// texture and radial falloff; jitter (offset/scale/alpha) is applied per
    /// dab at draw time, so one cached stamp per color/width covers an
    /// entire stroke — dabs along one stroke never rebuild the bitmap.
    private static var stampCache: [StampKey: NSImage] = [:]

    private struct StampKey: Hashable {
        let r, g, b: Int
        let width: Int
        let scale: Int
    }

    /// How many trailing dabs of a *live* (in-progress) stroke glow brighter
    /// than steady-state, and by how much.
    private static let bloomTrailDabs = 6
    private static let bloomAlphaBoost: CGFloat = 0.4
    private static let bloomSizeBoost: CGFloat = 0.25

    /// Draws a chalk stroke. `isLive` marks the one in-progress stroke being
    /// redrawn every frame while dragging — its newest dabs bloom brighter,
    /// then settle to the plain steady-state render the instant the stroke
    /// is committed and baked into `CanvasView`'s cache with `isLive: false`.
    /// No timer or wall-clock state needed: the "bloom then settle" moment
    /// falls out of the two render paths the caching work already built.
    static func draw(_ stroke: Stroke, isLive: Bool = false) {
        guard !stroke.points.isEmpty else { return }

        let dabs = ChalkBrush.resample(points: stroke.points)
        let seed = ChalkBrush.seed(for: stroke.points[0])
        let stamp = stamp(color: stroke.color, width: stroke.width)

        // Whole-stroke speed proxy: a fast drag spaces its raw input points
        // further apart, and chalk lays down less pigment when swiped
        // quickly. Applied uniformly rather than per-dab — cheap, and a
        // per-dab version would need to carry original spacing through
        // resampling for a difference no one would see.
        let speedAlpha = ChalkBrush.speedAlpha(pointSpacing: averageSpacing(of: stroke.points))

        for (index, center) in dabs.enumerated() {
            let jitter = ChalkBrush.dab(seed: seed, index: index)
            var alpha = jitter.alpha * speedAlpha
            var size = max(stroke.width * jitter.scale, 1)

            if isLive {
                let recency = dabs.count - 1 - index // 0 = newest, at the live tip
                if recency < bloomTrailDabs {
                    let bloom = 1 - CGFloat(recency) / CGFloat(bloomTrailDabs)
                    alpha = min(1, alpha + bloom * bloomAlphaBoost)
                    size *= 1 + bloom * bloomSizeBoost
                }
            }

            let origin = CGPoint(x: center.x + jitter.offset.dx - size / 2,
                                  y: center.y + jitter.offset.dy - size / 2)

            // Jitter and bloom mean the draw size almost never matches the
            // stamp's native size, so the default smooth interpolation would
            // re-blur grain that `renderStamp` just spent effort baking at
            // full device resolution. Nearest-neighbor keeps it crisp.
            NSGraphicsContext.current?.saveGraphicsState()
            NSGraphicsContext.current?.imageInterpolation = .none
            stamp.draw(in: NSRect(origin: origin, size: CGSize(width: size, height: size)),
                       from: .zero, operation: .sourceOver, fraction: alpha)
            NSGraphicsContext.current?.restoreGraphicsState()
        }
    }

    private static func averageSpacing(of points: [CGPoint]) -> CGFloat {
        guard points.count > 1 else { return 0 }
        var total: CGFloat = 0
        for i in 1..<points.count {
            total += hypot(points[i].x - points[i - 1].x, points[i].y - points[i - 1].y)
        }
        return total / CGFloat(points.count - 1)
    }

    private static func stamp(color: (r: CGFloat, g: CGFloat, b: CGFloat), width: CGFloat) -> NSImage {
        let scale = NSScreen.main?.backingScaleFactor ?? 2
        let key = StampKey(r: Int((color.r * 255).rounded()), g: Int((color.g * 255).rounded()), b: Int((color.b * 255).rounded()), width: Int(width.rounded()), scale: Int(scale.rounded()))
        if let cached = stampCache[key] { return cached }
        let image = renderStamp(color: color, width: width, scale: scale)
        stampCache[key] = image
        return image
    }

    /// Painted once per (color, width, scale) and cached — a pixel-by-pixel
    /// fill, but stamps are small (width capped at 40pt) so this stays well
    /// under a frame, same trade-off `ColorWheelPopup.renderWheel` makes.
    ///
    /// Backed by an explicit `NSBitmapImageRep` sized in device pixels (not
    /// just points) so the grain reads at full display resolution — plain
    /// `NSImage(size:).lockFocus()` doesn't reliably pick up the screen's
    /// backing scale, the same pitfall `CanvasView.makeCacheImage()` already
    /// works around for the stroke cache. Without this, the grain was baked
    /// at half the pixel density on Retina, reading as soft/blurry instead
    /// of crisp.
    private static func renderStamp(color: (r: CGFloat, g: CGFloat, b: CGFloat), width: CGFloat, scale: CGFloat) -> NSImage {
        // Headroom beyond `width`: jitter can scale a dab up to 1.3x, and the
        // radial falloff needs room to reach zero before the bitmap edge.
        let size = max(width, 1) * 1.6
        let pixelSize = max(Int((size * scale).rounded()), 1)
        let image = NSImage(size: NSSize(width: size, height: size))
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixelSize, pixelsHigh: pixelSize,
                                          bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                          colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return image }
        // rep.size must be set before the context is created — see the same
        // fix and full explanation in ColorWheelView.WheelCanvas.renderWheel.
        rep.size = NSSize(width: size, height: size)
        guard let context = NSGraphicsContext(bitmapImageRep: rep) else { return image }
        image.addRepresentation(rep)

        let center = CGPoint(x: size / 2, y: size / 2)
        let radius = size / 2
        let baseColor = NSColor(calibratedRed: color.r, green: color.g, blue: color.b, alpha: 1)

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        // Walk physical pixels (step = 1/scale points), not whole points, so
        // the grain is as fine as the actual display.
        //
        // Solid core, rough rim — not a smooth radial gradient. A continuous
        // falloff × continuous per-pixel alpha reads fine for one dab in
        // isolation, but dabs overlap constantly along a stroke (spacing is
        // smaller than a dab's own diameter), and stacking many translucent
        // soft-edged blobs via .sourceOver averages into haze. Real chalk is
        // locally high-contrast: solidly there or not, with only the rim
        // scattering into loose flecks. `coreRadius` pixels are always
        // painted near-opaque; only the outer rim drops pixels probabilistically.
        let coreRadius = radius * 0.55
        let step = 1 / scale
        var y: CGFloat = 0
        while y < size {
            var x: CGFloat = 0
            while x < size {
                let dx = x + step / 2 - center.x
                let dy = y + step / 2 - center.y
                let distance = hypot(dx, dy)
                guard distance <= radius else { x += step; continue }

                let included: Bool
                if distance <= coreRadius {
                    included = true
                } else {
                    let rimT = (distance - coreRadius) / (radius - coreRadius) // 0...1 across the rim
                    included = CGFloat.random(in: 0...1) > rimT
                }
                if included {
                    let opacity = CGFloat.random(in: 0.8...1) // solid fleck, not a fade
                    baseColor.withAlphaComponent(opacity).setFill()
                    NSRect(x: x, y: y, width: step, height: step).fill()
                }
                x += step
            }
            y += step
        }
        context.flushGraphics()
        NSGraphicsContext.restoreGraphicsState()
        return image
    }
}
